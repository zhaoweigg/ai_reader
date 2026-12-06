import SwiftUI

struct CompareBooksView: View {
    let books: [Book]
    let canShare: Bool
    let isSending: Bool
    let onCompare: (LibraryBookComparison.Question) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.leafTheme) private var theme
    @State private var selection: [String] = []
    @State private var topic = ""
    @State private var filter = ""
    @FocusState private var focused: Field?
    private enum Field: Hashable { case topic, filter }

    private var question: LibraryBookComparison.Question? {
        guard selection.count == 2,
              let first = books.first(where: { $0.fingerprint == selection[0] }),
              let second = books.first(where: { $0.fingerprint == selection[1] }) else { return nil }
        return LibraryBookComparison.Question(first: first, second: second, topic: topic)
    }

    private var visibleBooks: [Book] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return books.filter { query.isEmpty || "\($0.title) \($0.author)".localizedCaseInsensitiveContains(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(LibraryBookComparison.scope)
                        .accessibilityIdentifier("comparisonScope")
                    if canShare {
                        Text("When both books have a match, Leaf sends the two excerpts to your AI provider.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(LibraryBookComparison.sharingOff)
                            .accessibilityIdentifier("comparisonSharingOff")
                    }
                }.listRowBackground(theme.surface)
                Section {
                    TextField("Topic or phrase", text: $topic)
                        .focused($focused, equals: .topic)
                        .accessibilityIdentifier("comparisonTopic")
                        .onChange(of: topic) { _, value in topic = String(value.prefix(LibraryBookComparison.topicLimit)) }
                } footer: {
                    Text("Use a word or phrase that might appear in both books. Separate alternatives with commas. Each phrase can be up to 40 characters.")
                }.listRowBackground(theme.surface)
                Section {
                    if books.count < 2 { Text("Add two books to your library to try a comparison.") }
                    else {
                        TextField("Filter by title or author", text: $filter)
                            .focused($focused, equals: .filter)
                            .accessibilityIdentifier("comparisonBookFilter")
                        if visibleBooks.isEmpty { Text("No matching books.").foregroundStyle(.secondary) }
                        ForEach(visibleBooks) { book in choice(book) }
                    }
                } header: {
                    Text("Choose two books (\(selection.count) of 2 selected)")
                        .accessibilityIdentifier("comparisonSelectionCount")
                }.listRowBackground(theme.surface)
            }
            .leafFormStyle()
            .scrollDismissesKeyboard(.interactively)
            .submitLabel(.done)
            .onSubmit { focused = nil }
            .accessibilityIdentifier("comparisonForm")
            .navigationTitle("Compare two books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.canvas, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Compare") { if let question { onCompare(question) } }
                        .disabled(!canShare || isSending || question == nil)
                        .accessibilityIdentifier("sendBookComparison")
                }
            }
        }.tint(theme.accent)
    }

    private func choice(_ book: Book) -> some View {
        let selected = selection.contains(book.fingerprint)
        return Button {
            if selected { selection.removeAll { $0 == book.fingerprint } }
            else if selection.count < 2 { selection.append(book.fingerprint) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).foregroundStyle(theme.foreground)
                    if !book.author.isEmpty { Text(book.author).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? theme.accent : .secondary)
                    .accessibilityHidden(true)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!selected && selection.count >= 2)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("comparisonBook-\(book.title)")
    }
}

struct ComparisonEvidenceView: View {
    let evidence: [LibraryBookComparison.Evidence]
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Excerpts and coverage").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(evidence) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.book.title).font(.subheadline.weight(.semibold))
                    if !item.book.author.isEmpty { Text(item.book.author).font(.caption) }
                    Text(item.coverage).font(.caption)
                    if let excerpt = item.excerpt {
                        if !excerpt.chapter.isEmpty { Text(excerpt.chapter).font(.caption.weight(.medium)) }
                        Text(excerpt.text).font(.callout).textSelection(.enabled)
                    } else if item.indexed > 0 {
                        Text("No matching excerpt in the prepared text.").font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("comparisonEvidence-\(item.book.title)")
            }
        }.padding(.top, 4)
    }
}
