import SwiftUI

/// About this book, from Library: the book's own description, the scores the review sites
/// give it with where each comes from and how it was matched, and, once the book is
/// finished, the reader's private verdict and one favorite saved passage.
/// Full reviews and ending discussions stay out, so finishing a book exposes no ending.
struct BookAboutView: View {
    /// Lines of the description shown before More.
    static let descriptionPreviewLines = 6
    /// Characters of a saved passage shown in the passage menu.
    static let passageMenuLength = 80

    let bookID: UUID
    let onOpenBook: (UUID) -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var statisticsHistory: ReadingHistoryStore
    @EnvironmentObject private var journal: ReadingPlaceJournal
    @EnvironmentObject private var reviews: BookReviewStore
    @EnvironmentObject private var sync: ICloudSync
    @EnvironmentObject private var portions: ReadingPortionStore
    @Environment(\.leafTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase

    private enum Details: Equatable {
        case loading, notDownloaded, failed
        case loaded(description: String?, isbns: [String])
    }
    @State private var details: Details = .loading
    @State private var expanded = false
    @State private var draft = ""
    @State private var draftLoaded = false
    @State private var findingCover = false
    @FocusState private var verdictFocused: Bool

    private var book: Book? { library.book(bookID) }
    private var isbns: [String] { if case .loaded(_, let isbns) = details { return isbns } else { return [] } }
    private var detailsSettled: Bool { details != .loading }

    var body: some View {
        ScrollView {
            if let book {
                VStack(alignment: .leading, spacing: 22) {
                    header(book)
                    if let record = portions.record(book.fingerprint), let plan = record.plan,
                       case .finishBy(let date) = plan.amount {
                        PortionAboutSection(record: record, plan: plan, finishBy: date, isPDF: book.format == .pdf,
                                            localFile: library.isDownloaded(book) ? library.fileURL(book) : nil,
                                            onDownload: { onOpenBook(book.id) })
                    }
                    finishedButton(book)
                    if let series = book.series {
                        NavigationLink {
                            SeriesPageView(seriesID: series.id, onOpen: onOpenBook)
                        } label: { Label("View series", systemImage: "books.vertical").font(.body.weight(.semibold)) }
                        .accessibilityIdentifier("aboutViewSeries")
                    }
                    if journal.hasPlaces(book) { whereIReadLink(book) }
                    if statisticsHistory.settings.enabled || statisticsHistory.hasHistory(book: book.fingerprint) {
                        historyLink(book)
                    }
                    descriptionSection
                    scoresSection(book)
                    if book.isFinished || !(book.verdict?.isEmpty ?? true) { verdictSection(book) }
                }
                .padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
            } else {
                ContentUnavailableView("This book is no longer in your library", systemImage: "book.closed")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(theme.canvas.ignoresSafeArea())
        .navigationTitle("About this book")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("bookAbout")
        .task(id: bookID) { await loadDetails() }
        .onAppear {
            guard !draftLoaded else { return }
            draft = book?.verdict?.text ?? ""; draftLoaded = true
        }
        // The verdict is kept when the field is left, the sheet closes or the app goes to the background.
        .onChange(of: verdictFocused) { _, focused in if !focused { saveVerdict() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveVerdict() } }
        .onDisappear { saveVerdict() }
    }

    private func header(_ book: Book) -> some View {
        HStack(alignment: .top, spacing: 16) {
            BookCover(book: book, coverURL: library.coverURL(book)).frame(width: 78).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(book.title).font(.system(.title3, design: .serif)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(book.author).font(.subheadline).foregroundStyle(.secondary)
                    Text(book.lastOpenedAt == nil && !book.isFinished ? "Not started" : book.progressLabel)
                        .font(.caption.weight(.semibold)).foregroundStyle(book.isFinished ? theme.accent : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("aboutHeader")
                coverAction(book)
            }
            Spacer(minLength: 0)
        }
        .sheet(isPresented: $findingCover) {
            NavigationStack { FindCoverView(bookID: book.id, isbns: isbns) }
                .environment(\.leafTheme, theme).tint(theme.accent)
        }
    }

    /// Find cover for a book Leaf shows with its title-and-author placeholder; a quieter
    /// Change cover once it has art, a PDF's first page or a chosen cover included.
    @ViewBuilder private func coverAction(_ book: Book) -> some View {
        if library.hasArtwork(book) {
            Button("Change cover") { findingCover = true }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .accessibilityLabel("Change cover")
                .accessibilityIdentifier("aboutChangeCover")
        } else {
            Button { findingCover = true } label: {
                Label("Find cover", systemImage: "magnifyingglass").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .accessibilityIdentifier("aboutFindCover")
        }
    }

    /// Finished is set by hand here too, at any place in the book.
    /// One deliberate tap to the map: the book's page itself names no places.
    private func whereIReadLink(_ book: Book) -> some View {
        NavigationLink { WhereIReadView(edition: book.fingerprint) } label: {
            HStack(spacing: 12) {
                Image(systemName: "map").font(.title3).foregroundStyle(theme.accent).frame(width: 28)
                Text("Where I read").font(.body.weight(.semibold)).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(16).background(theme.surface, in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("aboutWhereIRead")
    }

    private func historyLink(_ book: Book) -> some View {
        NavigationLink {
            ReadingBookHistoryView(fingerprint: book.fingerprint, onOpenBook: onOpenBook)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.bar").font(.title3).foregroundStyle(theme.accent).frame(width: 28)
                Text("Reading history").font(.body.weight(.semibold)).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(16).background(theme.surface, in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("aboutReadingHistory")
    }

    private func finishedButton(_ book: Book) -> some View {
        Button {
            if book.isFinished { library.markUnfinished(book.id) } else { library.markFinished(book.id) }
        } label: {
            Label(book.isFinished ? "Mark as unfinished" : "Mark as finished",
                  systemImage: book.isFinished ? "arrow.uturn.backward.circle" : "checkmark.circle")
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("aboutFinished")
    }

    // MARK: Description

    @ViewBuilder private var descriptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Description").font(.headline).accessibilityAddTraits(.isHeader)
            switch details {
            case .loading:
                ProgressView("Reading the book’s details…").font(.subheadline).accessibilityIdentifier("aboutDescriptionLoading")
            case .notDownloaded:
                note(sync.isConnected
                     ? "The book is in iCloud Drive and not on this device yet. Open it once to download it, then its description appears here."
                     : "The book’s file is not on this device. If it is in iCloud Drive, reconnect in Settings › iCloud to download it.")
                    .accessibilityIdentifier("aboutDescriptionMissing")
            case .failed:
                note("The book’s details could not be read.").accessibilityIdentifier("aboutDescriptionMissing")
            case .loaded(let description, _):
                if let description, !description.isEmpty {
                    Text(description)
                        .font(.system(.body, design: .serif)).lineSpacing(3)
                        .lineLimit(expanded ? nil : Self.descriptionPreviewLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("aboutDescription")
                    HStack {
                        Button(expanded ? "Less" : "More") { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
                            .font(.subheadline.weight(.semibold))
                            .accessibilityLabel(expanded ? "Show less of the description" : "Show the whole description")
                            .accessibilityIdentifier("aboutDescriptionMore")
                        Spacer()
                        Text("From the book’s own file").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("aboutDescriptionSource")
                    }
                } else {
                    note("This book’s file carries no description.").accessibilityIdentifier("aboutDescriptionMissing")
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 16))
    }

    // MARK: Scores

    private func query(_ book: Book) -> BookReviewQuery { BookReviewQuery(title: book.title, author: book.author, isbns: isbns) }

    private func scoresSection(_ book: Book) -> some View {
        let query = query(book)
        let entry = detailsSettled ? reviews.reviews(for: query) : nil
        let unavailable = entry?.unavailable(on: .about) ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text("Scores").font(.headline).accessibilityAddTraits(.isHeader)
            note("Leaf automatically looks up ratings using this book’s ISBN or its title and author. Sources include Open Library, 豆瓣 and 微信读书.")
                .accessibilityIdentifier("aboutScoresDisclosure")
            if let entry, !entry.ratings.isEmpty {
                BookRatingCards(ratings: entry.ratings, edge: 16)
            }
            if !detailsSettled || reviews.isLoading(query, on: .about) && (entry == nil || !unavailable.isEmpty) {
                ProgressView("Looking for scores…").font(.subheadline).accessibilityIdentifier("aboutScoresLoading")
            } else if let entry {
                if !unavailable.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        note("\(ListFormatter.localizedString(byJoining: unavailable.map(\.title))) didn’t answer this time.")
                            .accessibilityIdentifier("aboutScoresUnavailable")
                        Button("Try again") { Task { await reviews.load(query, on: .about, force: true) } }
                            .font(.footnote.weight(.semibold)).accessibilityIdentifier("retryAboutScores")
                    }
                } else if entry.ratings.isEmpty {
                    note(query.isbns.isEmpty ? "No site has scores for this title and author." : "No site has scores for this edition.")
                        .accessibilityIdentifier("aboutScoresEmpty")
                }
                if !entry.ratings.isEmpty || !unavailable.isEmpty { matchNote(query) }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .task(id: detailsSettled ? query.key : "") { if detailsSettled { await reviews.load(query, on: .about) } }
    }

    /// How the scores were matched to this book, so a title match is not taken for this edition.
    private func matchNote(_ query: BookReviewQuery) -> some View {
        Label {
            Text(query.isbns.first.map { "Matched by this edition’s ISBN, \($0)." }
                 ?? "Matched by title and author only. The scores may belong to another edition.")
        } icon: { Image(systemName: query.isbns.isEmpty ? "exclamationmark.circle" : "checkmark.seal") }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("aboutScoresMatch")
    }

    // MARK: Verdict

    private func verdictSection(_ book: Book) -> some View {
        let passages = book.annotations.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let chosen = book.verdict?.passageID.flatMap { id in passages.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("My verdict").font(.headline).accessibilityAddTraits(.isHeader)
                Text(sync.isConnected ? "Private. It stays with the book in your library and your own iCloud Drive."
                                      : "Private. It stays with the book in your library.")
                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("verdictPrivacy")
            }
            TextField("What did you make of it?", text: $draft, axis: .vertical)
                .lineLimit(3...12)
                .focused($verdictFocused)
                .padding(12)
                .background(theme.canvas.opacity(0.6), in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25), lineWidth: 0.75))
                .onChange(of: draft) { _, text in if text.count > BookVerdict.textLimit { draft = String(text.prefix(BookVerdict.textLimit)) } }
                .accessibilityLabel("My verdict")
                .accessibilityIdentifier("verdictText")
            if draft.count > BookVerdict.textLimit - 200 {
                Text("\(BookVerdict.textLimit - draft.count) characters left").font(.caption2).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Favorite passage").font(.subheadline.weight(.semibold))
                    Spacer()
                    if !passages.isEmpty {
                        Menu {
                            Button("None") { choosePassage(nil) }
                            ForEach(passages) { passage in
                                Button { choosePassage(passage.id) } label: {
                                    Text(String(passage.text.prefix(Self.passageMenuLength)) + (passage.text.count > Self.passageMenuLength ? "…" : ""))
                                }
                            }
                        } label: {
                            Text(chosen == nil ? "Choose" : "Change").font(.subheadline.weight(.semibold))
                        }
                        .accessibilityLabel(chosen == nil ? "Choose a favorite passage" : "Change the favorite passage")
                        .accessibilityIdentifier("chooseVerdictPassage")
                    }
                }
                if let chosen {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5).fill(chosen.color.color).frame(width: 3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chosen.text).font(.system(.callout, design: .serif)).italic().fixedSize(horizontal: false, vertical: true)
                            if !chosen.chapter.isEmpty { Text(chosen.chapter).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Favorite passage: \(chosen.text)" + (chosen.chapter.isEmpty ? "" : ", \(chosen.chapter)"))
                    .accessibilityIdentifier("verdictPassage")
                } else if passages.isEmpty {
                    note("Highlight a line while reading, and you can keep one here.").accessibilityIdentifier("verdictNoPassages")
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(theme.surface, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("verdictSection")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func choosePassage(_ id: UUID?) {
        guard let book else { return }
        library.setVerdict(bookID, text: draftLoaded ? draft : book.verdict?.text ?? "", passageID: id)
    }

    private func saveVerdict() {
        guard draftLoaded, let book else { return }
        library.setVerdict(bookID, text: draft, passageID: book.verdict?.passageID)
    }

    private func loadDetails() async {
        guard let book, details == .loading else { return }
        guard library.isDownloaded(book), let url = library.fileURL(book) else { details = .notDownloaded; return }
        do {
            let metadata = try await BookMetadataLoader.load(book, from: url, cover: false)
            details = .loaded(description: metadata.description, isbns: metadata.isbns)
        } catch {
            if !Task.isCancelled { details = .failed }
        }
    }
}
