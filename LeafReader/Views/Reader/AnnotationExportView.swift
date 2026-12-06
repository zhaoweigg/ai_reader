import SwiftUI
import UIKit

/// Both Saved places and the Bookmarks tab present the same review.
struct AnnotationExportView: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("annotationExport.includesWrittenNotes") private var includesNotes = AnnotationExportReview.includesNotesByDefault
    @State private var review: AnnotationExportReview
    @State private var document: AnnotationExportDocument?
    @State private var showsPreview = false
    @State private var showsChange = false
    @State private var showsChangeAlert = false
    @State private var previewRevision = 0
    @State private var shareFile: AnnotationExportFile?
    @State private var showsShare = false
    @State private var didShare = false
    @State private var shareError: String?

    init(book: Book) { _review = State(initialValue: AnnotationExportReview(book: book)) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(review.title.isEmpty ? "Untitled book" : review.title).font(.headline)
                        Text(selectionCount).font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("exportPassageCount")
                    }.accessibilityElement(children: .combine)
                    Toggle("Include my written notes", isOn: $includesNotes)
                        .accessibilityIdentifier("exportIncludesWrittenNotes")
                }.listRowBackground(theme.surface)

                if review.passages.isEmpty {
                    Section {
                        Text("This book has no saved highlights or notes to export.").foregroundStyle(.secondary)
                    }.listRowBackground(theme.surface)
                } else {
                    Section {
                        selectionActions
                        ForEach(review.passages) { passage in passageRow(passage) }
                    } header: { Text("Passages") } footer: {
                        if review.selected.isEmpty { Text("Select a passage to preview your export.") }
                    }.listRowBackground(theme.surface)
                }
            }
            .leafFormStyle()
            .navigationTitle("Review export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Preview", action: openPreview).disabled(review.selected.isEmpty)
                        .accessibilityIdentifier("exportPreview")
                }
            }
            .navigationDestination(isPresented: $showsPreview) {
                if let document { preview(document) }
            }
        }
        .environment(\.leafTheme, theme)
        .tint(theme.accent)
        .preferredColorScheme(theme.colorScheme)
        .sheet(isPresented: $showsShare, onDismiss: finishShare) {
            if let shareFile {
                AnnotationExportActivity(url: shareFile.url) { completed, error in
                    didShare = completed
                    if error != nil { shareError = "The destination couldn’t receive the file. You can try again." }
                    showsShare = false
                }
            }
        }
        .alert("Couldn’t share export", isPresented: Binding(get: { shareError != nil && !showsShare }, set: { if !$0 { shareError = nil } })) {
            Button("OK") { shareError = nil }
        } message: { Text(shareError ?? "") }
        .alert("Saved passages changed", isPresented: $showsChangeAlert) {
            Button("OK", role: .cancel) {}
        } message: { Text("Review the updated preview before sharing again.") }
    }

    private var selectionCount: String {
        if review.passages.count == 1 { return "\(review.selected.count) of 1 passage selected" }
        return "\(review.selected.count) of \(review.passages.count) passages selected"
    }

    private var selectionActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { selectAll; selectNone }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading) { selectAll; selectNone }
        }
        .buttonStyle(.borderless)
    }

    private var selectAll: some View {
        Button("Select all") { review.selectAll(true) }
            .disabled(review.selected.count == review.passages.count)
            .accessibilityIdentifier("exportSelectAll")
            .frame(minHeight: 44)
    }

    private var selectNone: some View {
        Button("Select none") { review.selectAll(false) }
            .disabled(review.selected.isEmpty)
            .accessibilityIdentifier("exportSelectNone")
            .frame(minHeight: 44)
    }

    private func passageRow(_ passage: AnnotationExportReview.Passage) -> some View {
        let selected = review.selected.contains(passage.id)
        return Button { review.toggle(passage.id) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? theme.accent : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: passage.locationLabel).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: passage.text).lineLimit(3).foregroundStyle(.primary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityIdentifier("exportPassage-\(passage.id)")
    }

    private func preview(_ document: AnnotationExportDocument) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if showsChange {
                    Label("Saved passages changed. Review this updated preview before sharing.", systemImage: "info.circle")
                        .font(.subheadline).foregroundStyle(.primary)
                        .accessibilityIdentifier("exportChangedNotice")
                }
                if document.passageCount == 0 {
                    ContentUnavailableView("No passages selected", systemImage: "highlighter",
                                           description: Text("Go back to choose passages to export."))
                } else {
                    Label(document.filename, systemImage: "doc.text")
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("exportFilename")
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(document.blocks.indices, id: \.self) { index in
                            Text(verbatim: document.blocks[index])
                                .font(.system(.body, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("exportMarkdownBlock-\(index)")
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .id(previewRevision)
        .background(theme.canvas)
        .navigationTitle("Markdown preview")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Share", action: share).disabled(document.passageCount == 0 || showsShare)
                    .accessibilityIdentifier("exportShare")
            }
        }
    }

    private func openPreview() {
        showsChange = review.refresh(from: library.book(review.bookID))
        document = review.document(includesNotes: includesNotes)
        showsPreview = true
    }

    private func share() {
        guard let document, document.passageCount > 0, shareFile == nil else { return }
        if review.refresh(from: library.book(review.bookID)) {
            self.document = review.document(includesNotes: document.includesNotes)
            showsChange = true
            previewRevision += 1
            showsChangeAlert = true
            return
        }
        do {
            shareFile = try AnnotationExportFile(document: document)
            didShare = false
            showsShare = true
        } catch {
            shareError = "Leaf couldn’t create the Markdown file. You can try again."
        }
    }

    private func finishShare() {
        shareFile?.remove()
        shareFile = nil
        if didShare { dismiss() }
    }
}

private struct AnnotationExportActivity: UIViewControllerRepresentable {
    let url: URL
    let onCompletion: (Bool, Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, error in onCompletion(completed, error) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
