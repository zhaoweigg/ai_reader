import SwiftUI
import PhotosUI

private struct CoverSearchKey: EnvironmentKey {
    static let defaultValue: any CoverSearching = CoverSearchClient()
}
extension EnvironmentValues {
    /// Where Find cover looks covers up; UI tests put a stand-in here.
    var coverSearch: any CoverSearching {
        get { self[CoverSearchKey.self] }
        set { self[CoverSearchKey.self] = newValue }
    }
}

/// Looks covers up for one book, step by step, and keeps what each site gave.
@MainActor
final class CoverFinder: ObservableObject {
    enum Phase: Equatable { case idle, searching, done }
    @Published private(set) var phase = Phase.idle
    /// Every checked cover so far, distinct; the sheet shows the first four.
    @Published private(set) var results: [CoverResult] = []
    /// Lookups whose site did not answer, each offered again with Retry.
    @Published private(set) var failed: [CoverLookup] = []
    @Published private(set) var retrying: Set<CoverLookup> = []
    /// The ISBN found covers; the title search for other editions has not run yet.
    @Published private(set) var offersOtherEditions = false
    private(set) var query = CoverQuery(title: "", author: "")
    private var digests: Set<String> = []
    private var work: Task<Void, Never>?

    var shown: [CoverResult] { Array(results.prefix(CoverMatching.maximumResults)) }

    func cancel() { work?.cancel(); work = nil }

    /// Back to before any search, for new words in the fields.
    func reset() {
        cancel()
        query = CoverQuery(title: "", author: "")
        phase = .idle; results = []; failed = []; retrying = []; digests = []; offersOtherEditions = false
    }

    /// Only this starts a lookup. Edits to the title or author skip the ISBN.
    func search(_ query: CoverQuery, useISBN: Bool, service: any CoverSearching) {
        cancel()
        self.query = query
        results = []; failed = []; retrying = []; digests = []; offersOtherEditions = false
        phase = .searching
        work = Task { [weak self] in
            guard let self else { return }
            let isbnSteps = useISBN ? CoverLookup.isbnSteps(query) : []
            if !isbnSteps.isEmpty {
                await self.run(isbnSteps, service: service)
                guard !Task.isCancelled else { return }
                // Absent or unsuccessful: on to the title and author.
                if self.results.isEmpty { await self.run(CoverLookup.titleSteps(query), service: service) }
                else { self.offersOtherEditions = !CoverLookup.titleSteps(query).isEmpty }
            } else {
                await self.run(CoverLookup.titleSteps(query), service: service)
            }
            guard !Task.isCancelled else { return }
            self.phase = .done
        }
    }

    func otherEditions(service: any CoverSearching) {
        guard offersOtherEditions else { return }
        offersOtherEditions = false
        phase = .searching
        let query = query
        work = Task { [weak self] in
            await self?.run(CoverLookup.titleSteps(query), service: service)
            guard !Task.isCancelled else { return }
            self?.phase = .done
        }
    }

    func retry(_ lookup: CoverLookup, service: any CoverSearching) {
        guard failed.contains(lookup), !retrying.contains(lookup) else { return }
        failed.removeAll { $0 == lookup }
        retrying.insert(lookup)
        Task { [weak self] in
            await self?.run([lookup], service: service)
            self?.retrying.remove(lookup)
        }
    }

    private func run(_ steps: [CoverLookup], service: any CoverSearching) async {
        let query = query
        await withTaskGroup(of: (CoverLookup, Result<[CoverResult], Error>).self) { group in
            for step in steps {
                group.addTask { (step, await Result { try await Self.check(step, query: query, service: service) }) }
            }
            for await (step, outcome) in group {
                guard !Task.isCancelled, self.query == query else { continue }
                switch outcome {
                case .success(let found): add(found)
                case .failure: if !failed.contains(step) { failed.append(step) }
                }
            }
        }
    }

    private func add(_ found: [CoverResult]) {
        for result in found where !results.contains(where: { $0.candidate.imageURL == result.candidate.imageURL }) {
            guard digests.insert(result.digest).inserted else { continue }
            results.append(result)
        }
        // Surer matches first, then site by site in a fixed order, whichever answered first.
        func site(_ result: CoverResult) -> Int { CoverSite.allCases.firstIndex(of: result.candidate.site) ?? 0 }
        results = results.enumerated().sorted {
            ($0.element.match.rawValue, site($0.element), $0.offset) < ($1.element.match.rawValue, site($1.element), $1.offset)
        }.map(\.element)
    }

    /// One site's covers for one step: matched to the book, then each image fetched and
    /// kept only when it is at least 400 pixels wide.
    nonisolated static func check(_ step: CoverLookup, query: CoverQuery, service: any CoverSearching) async throws -> [CoverResult] {
        let offered = try await service.candidates(step, query: query)
        var seen: Set<URL> = []
        let matched = offered.compactMap { candidate -> (CoverCandidate, CoverMatch)? in
            guard seen.insert(candidate.imageURL).inserted, let match = CoverMatching.match(candidate, query: query) else { return nil }
            return (candidate, match)
        }.prefix(8)
        return await withTaskGroup(of: (Int, CoverResult?).self) { group in
            for (index, (candidate, match)) in matched.enumerated() {
                group.addTask {
                    guard let data = try? await service.image(candidate), let size = CustomCoverFiles.pixelSize(data),
                          Int(size.width) >= CoverMatching.minimumWidth else { return (index, nil) }
                    return (index, CoverResult(candidate: candidate, match: match, image: data, pixelWidth: Int(size.width)))
                }
            }
            var checked: [(Int, CoverResult)] = []
            for await (index, result) in group { if let result { checked.append((index, result)) } }
            return checked.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

/// The sheet behind About this book's Find cover and Change cover: an editable title and
/// author, what Search online will send, up to four covers, Photos, and Use cover.
struct FindCoverView: View {
    let bookID: UUID
    /// The ISBNs the book's own file declares; none for a book still in iCloud Drive.
    let isbns: [String]
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @Environment(\.coverSearch) private var service
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var finder = CoverFinder()

    private enum Choice: Equatable {
        case result(String)
        case photo(Data)
    }
    @State private var title = ""
    @State private var author = ""
    @State private var loaded = false
    @State private var editing = false
    @State private var choice: Choice?
    @State private var photoItem: PhotosPickerItem?
    @State private var photoError: String?
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var focusedField: Field?
    private enum Field { case title, author }

    private var book: Book? { library.book(bookID) }
    private var originalTitle: String { book?.title ?? "" }
    private var originalAuthor: String { CoverQuery.isUnknownAuthor(book?.author ?? "") ? "" : book?.author ?? "" }
    private var edited: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines) != originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            || author.trimmingCharacters(in: .whitespacesAndNewlines) != originalAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var query: CoverQuery { CoverQuery(title: title, author: author, isbns: edited ? [] : isbns) }
    private var selectedResult: CoverResult? {
        if case .result(let id) = choice { return finder.shown.first { $0.id == id } }
        return nil
    }
    private var chosenImage: Data? {
        switch choice {
        case .result: return selectedResult?.image
        case .photo(let data): return data
        case nil: return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                searchField
                if let book, library.hasCustomCover(book) { currentCover(book) }
                switch finder.phase {
                case .idle: privacy
                case .searching:
                    if finder.shown.isEmpty {
                        ProgressView("Looking for covers…").font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 24)
                            .accessibilityIdentifier("coverSearchLoading")
                    } else { results }
                case .done:
                    if finder.shown.isEmpty { noMatches } else { results }
                }
                failures
                if case .photo(let data) = choice { photoPreview(data) }
                if let photoError { note(photoError).accessibilityIdentifier("coverPhotoError") }
                // At the largest sizes a pinned bar would cover half the sheet; its buttons
                // scroll with the sheet instead, after everything else.
                if large { actions.padding(.top, 8) }
            }
            .padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .hidesBottomScrollEdgeCopy()
        .safeAreaInset(edge: .bottom) {
            if !large {
                actions.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
                    .frame(maxWidth: 720).frame(maxWidth: .infinity)
                    .background(theme.canvas.ignoresSafeArea(edges: .bottom))
            }
        }
        .background(theme.canvas.ignoresSafeArea())
        .navigationTitle(library.hasArtwork(book ?? placeholderBook) ? "Change cover" : "Find cover")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel", systemImage: "xmark") { finder.cancel(); dismiss() }
                    .labelStyle(.iconOnly).accessibilityIdentifier("closeFindCover")
            }
        }
        .onAppear {
            guard !loaded else { return }
            title = originalTitle; author = originalAuthor; loaded = true
            // A TXT file has no title or author of its own beyond its name: start ready to edit.
            if book?.format == .txt || originalAuthor.isEmpty && isbns.isEmpty { editing = true }
        }
        .onDisappear { finder.cancel() }
        .onChange(of: photoItem) { _, item in loadPhoto(item) }
        .interactiveDismissDisabled(saving)
    }

    private var large: Bool { typeSize.isAccessibilitySize }

    private var placeholderBook: Book { Book(id: bookID, title: "", author: "", fileName: "", format: .epub, fingerprint: "") }

    // MARK: Search field

    private var searchField: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editing {
                VStack(spacing: 0) {
                    labeledField("Title", text: $title, field: .title).accessibilityIdentifier("coverSearchTitle")
                    Divider().padding(.leading, 14)
                    labeledField("Author", text: $author, field: .author).accessibilityIdentifier("coverSearchAuthor")
                }
                .background(theme.surface, in: .rect(cornerRadius: 14))
                let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                layout {
                    Text("Changes here only search; the book keeps its own title and author.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !large { Spacer(minLength: 8) }
                    if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Done") { focusedField = nil; withAnimation(.easeInOut(duration: 0.2)) { editing = false } }
                            .font(.subheadline.weight(.semibold)).accessibilityIdentifier("coverSearchDone")
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text(summary).font(.body).lineLimit(large ? 4 : 2).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Edit") { withAnimation(.easeInOut(duration: 0.2)) { editing = true }; focusedField = .title }
                        .font(.subheadline.weight(.semibold))
                        .accessibilityLabel("Edit the title and author to search for")
                        .accessibilityIdentifier("coverSearchEdit")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(theme.surface, in: .capsule)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("coverSearchSummary")
            }
        }
        .onChange(of: title) { _, _ in fieldsChanged() }
        .onChange(of: author) { _, _ in fieldsChanged() }
    }

    private var summary: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines), a = author.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? t : t + " · " + a
    }

    private func labeledField(_ label: String, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.subheadline).foregroundStyle(.secondary).frame(minWidth: 52, alignment: .leading)
            TextField(label == "Author" ? "Optional" : "Title", text: text)
                .focused($focusedField, equals: field)
                .submitLabel(field == .title ? .next : .done)
                .onSubmit { focusedField = field == .title ? .author : nil }
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    /// New words mean a new search: earlier covers are for the old words.
    private func fieldsChanged() {
        guard loaded, finder.phase != .idle || !finder.failed.isEmpty else { return }
        finder.reset()
        if case .result = choice { choice = nil }
    }

    // MARK: Privacy

    /// What Search online sends to whom, shown before anything is sent.
    private var privacy: some View {
        let query = query
        let isbnSteps = CoverLookup.isbnSteps(query), titleSteps = CoverLookup.titleSteps(query)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Search online sends").font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(CoverDisclosure.rows(query: query), id: \.self) { row in
                    Label { Text(row).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "arrow.up.right") }
                        .font(.footnote)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("coverSearchSends")
            Text(CoverDisclosure.footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("coverSearchPrivacy")
            Button {
                focusedField = nil; editing = false
                choice = choice.flatMap { if case .photo = $0 { return $0 } else { return nil } }
                finder.search(query, useISBN: !isbnSteps.isEmpty, service: service)
            } label: {
                Label("Search online", systemImage: "magnifyingglass").font(.body.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(isbnSteps.isEmpty && titleSteps.isEmpty)
            .accessibilityIdentifier("coverSearchOnline")
            if !query.hasAuthor, isbnSteps.isEmpty {
                note("Without an author, covers are matched by title only and may belong to a different book.")
                    .accessibilityIdentifier("coverTitleOnlyNote")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 16))
    }

    // MARK: Results

    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            // At most four covers, so every tile exists at once; one column at the largest sizes.
            let shown = Array(finder.shown.enumerated()), columns = large ? 1 : 2
            VStack(spacing: 18) {
                ForEach(Array(stride(from: 0, to: shown.count, by: columns)), id: \.self) { start in
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(shown[start..<min(start + columns, shown.count)], id: \.element.id) { index, result in tile(result, index: index) }
                        if start + columns > shown.count { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                    }
                }
            }
            if let selected = selectedResult {
                VStack(alignment: .leading, spacing: 4) {
                    Label(selected.match.label, systemImage: selected.match == .isbn ? "checkmark.seal" : "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("coverSelectedMatch")
                    if let page = selected.candidate.pageURL {
                        Link("See it on \(selected.candidate.site.title)", destination: page).font(.footnote.weight(.semibold))
                            .accessibilityIdentifier("coverSelectedSource")
                    }
                }
                .frame(maxWidth: .infinity)
            } else if finder.phase == .done {
                note("Tap a cover to preview it.").frame(maxWidth: .infinity)
            }
            if finder.phase == .searching {
                ProgressView().frame(maxWidth: .infinity).accessibilityIdentifier("coverSearchLoading")
            }
            if finder.offersOtherEditions, finder.phase == .done {
                VStack(alignment: .leading, spacing: 4) {
                    Button { finder.otherEditions(service: service) } label: {
                        Label("Other editions", systemImage: "square.stack").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("coverOtherEditions")
                    note(CoverDisclosure.otherEditions(query: finder.query)).accessibilityIdentifier("coverOtherEditionsSends")
                }
            }
        }
    }

    private func tile(_ result: CoverResult, index: Int) -> some View {
        let selected = choice == .result(result.id)
        let candidate = result.candidate
        return Button {
            choice = selected ? nil : .result(result.id)
        } label: {
            VStack(spacing: 6) {
                coverImage(result.image, selected: selected)
                Text([candidate.title, candidate.author].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote.weight(.medium)).foregroundStyle(.primary).lineLimit(large ? 4 : 2).multilineTextAlignment(.center)
                Text([candidate.site.title, candidate.year].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if result.match == .isbn {
                    Text("ISBN match").font(.caption2.weight(.semibold)).foregroundStyle(theme.accent)
                } else if result.match == .titleOnly {
                    Text("May be a different book").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(result))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("coverResult-\(index)")
    }

    private func accessibilityLabel(_ result: CoverResult) -> String {
        let candidate = result.candidate
        var parts = [candidate.title]
        if !candidate.author.isEmpty { parts.append(candidate.author) }
        parts.append(candidate.site.title)
        if let year = candidate.year { parts.append(year) }
        parts.append(result.match.label)
        return parts.joined(separator: ", ")
    }

    /// The cover at its own shape; a selected one is outlined at its edge, with a check in its corner.
    private func coverImage(_ data: Data, selected: Bool) -> some View {
        Group {
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? theme.accent : .clear, lineWidth: 3))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.title3).symbolRenderingMode(.palette)
                                .foregroundStyle(theme.onAccent, theme.accent).offset(x: 9, y: -9)
                        }
                    }
                    .shadow(color: .black.opacity(0.15), radius: 5, x: 1, y: 4)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.2))
            }
        }
        .frame(maxWidth: .infinity).frame(height: 190)
    }

    private var noMatches: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No covers found").font(.headline)
            note(finder.failed.isEmpty
                 ? "No site has a large enough cover for this title and author. Edit the search or choose a picture from Photos."
                 : "The sites that answered have no cover for it. Retry the others, edit the search, or choose from Photos.")
            Button("Search again") { finder.search(query, useISBN: !query.isbns.isEmpty, service: service) }
                .font(.subheadline.weight(.semibold)).accessibilityIdentifier("coverSearchAgain")
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("coverNoMatches")
    }

    @ViewBuilder private var failures: some View {
        if !finder.failed.isEmpty || !finder.retrying.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                let failed = finder.failed
                ForEach(CoverFailureText.ordered(failed), id: \.self) { lookup in
                    let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                    layout {
                        note(CoverFailureText.note(lookup, among: failed))
                        if !large { Spacer() }
                        Button("Retry") { finder.retry(lookup, service: service) }
                            .font(.subheadline.weight(.semibold))
                            .accessibilityLabel(CoverFailureText.retryLabel(lookup, among: failed))
                            .accessibilityIdentifier("coverRetry-\(lookup.site.rawValue)-\(lookup.kind == .isbn ? "isbn" : "title")")
                    }
                }
                ForEach(Array(finder.retrying), id: \.self) { lookup in
                    ProgressView("Asking \(lookup.site.title) again…").font(.footnote)
                }
            }
        }
    }

    // MARK: Current cover

    private func currentCover(_ book: Book) -> some View {
        let original = library.hasOriginalArt(book)
        return HStack(spacing: 14) {
            BookCover(book: book, coverURL: library.coverURL(book)).frame(width: 48).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Your chosen cover").font(.subheadline.weight(.semibold))
                if let source = book.coverChoice?.source { Text("From \(source)").font(.caption).foregroundStyle(.secondary) }
                Button(original ? "Restore original" : "Remove cover", role: original ? nil : .destructive) {
                    do { try library.resetCover(book.id); dismiss() }
                    catch { saveError = CustomCoverError.unavailable.localizedDescription }
                }
                .font(.subheadline.weight(.semibold))
                .accessibilityLabel(original ? "Restore the book’s original cover" : "Remove the chosen cover")
                .accessibilityIdentifier(original ? "coverRestoreOriginal" : "coverRemove")
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("coverCurrent")
    }

    // MARK: Photos

    private func photoPreview(_ data: Data) -> some View {
        VStack(spacing: 6) {
            coverImage(data, selected: true).frame(maxWidth: 170)
            Text("From Photos").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Picture from Photos, selected")
        .accessibilityIdentifier("coverPhotoPreview")
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        photoError = nil
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self), UIImage(data: data) != nil else { throw CustomCoverError.unreadable }
                choice = .photo(data)
            } catch { photoError = CustomCoverError.unreadable.localizedDescription }
            photoItem = nil
        }
    }

    // MARK: Bottom bar

    /// Choose from Photos and Use cover: pinned in a bar, or stacked full width in the
    /// scrolling sheet at the largest sizes.
    private var actions: some View {
        VStack(spacing: large ? 14 : 6) {
            if let saveError { note(saveError).accessibilityIdentifier("coverSaveError") }
            if large {
                useButton
                photosButton.multilineTextAlignment(.center).frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 12) {
                    photosButton
                    Spacer(minLength: 8)
                    useButton
                }
            }
        }
    }

    private var useButton: some View {
        Button { save() } label: {
            Group {
                if saving { ProgressView().tint(theme.onAccent) }
                else { Text("Use cover").font(.body.weight(.semibold)) }
            }
            .frame(minWidth: 96, maxWidth: large ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        .disabled(chosenImage == nil || saving)
        .accessibilityIdentifier("coverUse")
    }

    @ViewBuilder private var photosButton: some View {
        #if DEBUG
        if UITesting.flag(.coverPhotoFixture) {
            // The system picker runs in its own process; UI tests hand over a fixture photo instead.
            Button("Choose from Photos") { choice = .photo(UITestCoverSearchClient.photo()) }
                .font(.body.weight(.semibold)).accessibilityIdentifier("coverChoosePhoto")
        } else {
            systemPhotosButton
        }
        #else
        systemPhotosButton
        #endif
    }

    private var systemPhotosButton: some View {
        PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
            Text("Choose from Photos").font(.body.weight(.semibold))
        }
        .accessibilityIdentifier("coverChoosePhoto")
    }

    private func save() {
        guard let data = chosenImage, !saving else { return }
        let source: String
        switch choice {
        case .result: source = selectedResult?.candidate.site.title ?? "Online"
        default: source = "Photos"
        }
        saving = true; saveError = nil
        Task {
            do {
                try await library.setCustomCover(bookID, image: data, source: source)
                saving = false
                dismiss()
            } catch {
                saving = false
                saveError = (error as? LocalizedError)?.errorDescription ?? CustomCoverError.unavailable.localizedDescription
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The words that say, before anything is sent, which site gets which field.
enum CoverDisclosure {
    static let footer = "Only Search online sends anything. Image hosts see which covers load. Nothing from the book’s text, your photos, notes or places is sent."

    static func rows(query: CoverQuery) -> [String] {
        var rows: [String] = []
        let isbnSteps = CoverLookup.isbnSteps(query), titleSteps = CoverLookup.titleSteps(query)
        if let isbn = query.isbns.first {
            rows.append("\(sites(isbnSteps)): the ISBN, \(isbn)")
            if !titleSteps.isEmpty { rows.append("If the ISBN finds no cover, \(titleSentence(query, titleSteps))") }
        } else if !titleSteps.isEmpty {
            rows.append(titleSentence(query, titleSteps).prefix(1).uppercased() + titleSentence(query, titleSteps).dropFirst())
        }
        return rows
    }

    static func otherEditions(query: CoverQuery) -> String {
        let steps = sites(CoverLookup.titleSteps(query))
        if query.isChinese { return "Other editions sends the title to \(steps)" + (query.hasAuthor ? "; Leaf checks the author itself." : ".") }
        return query.hasAuthor ? "Other editions sends the title and author to \(steps)." : "Other editions sends the title to \(steps)."
    }

    private static func sites(_ steps: [CoverLookup]) -> String {
        ListFormatter.localizedString(byJoining: steps.map(\.site.title))
    }

    private static func titleSentence(_ query: CoverQuery, _ steps: [CoverLookup]) -> String {
        if query.isChinese {
            return "\(sites(steps)) get the title, “\(query.title)”" + (query.hasAuthor ? "; Leaf checks the author itself." : ".")
        }
        return query.hasAuthor ? "\(sites(steps)) gets the title and author, “\(query.title)” by \(query.author)."
            : "\(sites(steps)) gets the title, “\(query.title)”."
    }
}

private extension View {
    /// iOS 26 draws a soft copy of the scrolled text under a bottom inset; the bar has its own
    /// solid backing, so the copy would only show through as ghost text.
    @ViewBuilder func hidesBottomScrollEdgeCopy() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .bottom) } else { self }
    }
}
