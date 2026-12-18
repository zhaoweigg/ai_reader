import SwiftUI

extension EnvironmentValues {
    /// Reading statistics, for the screens: settings, the receipt and the switches. Nil in previews.
    @Entry var readingHistory: (any ReadingHistoryQuerying)? = nil
}

struct ReadingHistorySettingsView: View {
    @EnvironmentObject private var history: ReadingHistoryStore

    var body: some View {
        ReadingHistorySettingsPage(history: history, bookCard: { history.cards[$0] })
            .guideHelp(.history)
    }
}

private struct ReadingHistorySettingsPage: View {
    @StateObject private var model: ReadingStatisticsModel
    let bookCard: (String) -> HistoryBookCard?
    @State private var confirmClear = false
    @State private var clearFailed = false
    @AppStorage(WeekGoal.defaultsKey) private var weekGoalData: Data?
    private var history: any ReadingHistoryQuerying { model.history }
    private var device: String { ReadingHistoryWording.device }

    init(history: any ReadingHistoryQuerying, bookCard: @escaping (String) -> HistoryBookCard?) {
        _model = StateObject(wrappedValue: ReadingStatisticsModel(history: history))
        self.bookCard = bookCard
    }

    var body: some View {
        HistoryPage(title: "Reading history") {
            if history.isAvailable {
                HistoryCard {
                    Toggle("Keep reading history", isOn: Binding(get: { history.settings.enabled }, set: history.setEnabled))
                        .font(.headline).accessibilityIdentifier("historyEnabled")
                    receiptLine
                }
                ReadingHistoryCountingCard()
                controls
                Text("On \(device) and in its backup. Not synced. It holds no places and no text from your books or your questions, and Ask Leaf cannot read it.")
                    .font(.footnote).historySecondaryForeground()
            } else {
                HistoryUnavailable()
            }
        }
        .confirmationDialog("Clear reading history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear reading history", role: .destructive) {
                do { try history.clearAll() }
                catch { clearFailed = true }
            }.accessibilityIdentifier("confirmHistoryClear")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("cancelHistoryClear")
        } message: {
            if WeekGoal.load(weekGoalData) != nil {
                Text("This permanently clears recorded reading and listening time and Ask Leaf counts from \(device). Your weekly target stays and this week’s progress starts again.")
            } else {
                Text("This permanently clears recorded reading and listening time and Ask Leaf counts from \(device).")
            }
        }
        .alert("Could not clear reading history", isPresented: $clearFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private var receiptLine: some View {
        Text(receiptText)
            .font(.footnote).historySecondaryForeground().padding(.top, 4)
            .accessibilityIdentifier("historyReceipt")
    }

    private var receiptText: String {
        let receipt = model.receipt
        let settings = history.settings
        guard settings.enabled || receipt.since != nil else { return String(localized: "Off") }
        let line = ReadingHistoryWording.receipt(receipt, calendar: history.calendar)
        if !settings.enabled { return String(localized: "Off · \(line)") }
        return settings.paused ? String(localized: "Paused · \(line)") : line
    }

    private var controls: some View {
        HistoryCard {
            NavigationLink {
                HistoryPage(title: "Pause reading history") {
                    HistoryCard {
                        Toggle("Pause on \(device)", isOn: Binding(get: { history.settings.paused }, set: history.setPaused))
                            .accessibilityIdentifier("historyPaused")
                        Text("Pause recording reading, listening and Ask Leaf counts. You can resume any time.")
                            .font(.subheadline).historySecondaryForeground().padding(.top, 8)
                    }
                }
            } label: {
                settingsRow("Pause on \(device)", value: history.settings.paused ? "On" : "Off")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("openHistoryPause")
            Divider()
            NavigationLink {
                ReadingHistoryBooksLeftOut(model: model, bookCard: bookCard)
            } label: {
                settingsRow("Books left out", value: history.settings.leftOut.isEmpty ? "None" : history.settings.leftOut.count.formatted())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("openHistoryLeftOut")
            Divider()
            Button("Clear reading history…", role: .destructive) { confirmClear = true }
                .foregroundStyle(.red).buttonStyle(.plain)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                .accessibilityIdentifier("historyClear")
        }
    }

    private func settingsRow(_ title: LocalizedStringKey, value: String) -> some View {
        HistoryPair {
            Text(title)
        } trailing: {
            HStack(spacing: 5) {
                Text(value)
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
            }.historySecondaryForeground()
        }
    }
}

struct ReadingHistoryCountingCard: View {
    private let explanations: [LocalizedStringKey] = [
        "**Reading** time is estimated. A turn or scroll confirms time on the page you just left, up to three minutes.",
        "The last page can count after three confirmed turns, for up to its time on screen, the middle page time of the sitting, or three minutes, whichever is shortest.",
        "**Listening** counts the time Leaf is speaking, whatever the speed, even with the screen locked.",
        "Opening a book, searching, jumping through Contents and previews count nothing.",
        "**Ask Leaf** questions are counted, never their words. Time with Ask Leaf open adds no reading time.",
        "A slow, careful page can count for less than you spent on it."
    ]

    var body: some View {
        HistoryCard {
            HistoryHeading(title: "How it is counted")
            ForEach(explanations.indices, id: \.self) { index in
                if index > 0 { Divider() }
                Text(explanations[index]).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 9)
            }
        }
    }
}

private struct ReadingHistoryBooksLeftOut: View {
    @ObservedObject var model: ReadingStatisticsModel
    let bookCard: (String) -> HistoryBookCard?
    @EnvironmentObject private var library: LibraryStore
    @State private var clearing: String?
    @State private var clearFailed = false

    private var history: any ReadingHistoryQuerying { model.history }
    private var owned: [Book] { library.books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }

    var body: some View {
        HistoryPage(title: "Books left out") {
            if history.isAvailable {
                Text("Leaving a book out stops recording new activity for it. You can also clear what has already been recorded.")
                    .font(.subheadline).historySecondaryForeground()
                let excluded = Set(history.settings.leftOut).subtracting(owned.map(\.fingerprint)).sorted()
                if owned.isEmpty && excluded.isEmpty {
                    HistoryCard { Text("No books to leave out.") }
                }
                ForEach(owned) { book in
                    bookCard(title: book.title, fingerprint: book.fingerprint)
                }
                ForEach(excluded, id: \.self) { fingerprint in
                    let title = bookCard(fingerprint)?.title ?? String(localized: "Removed book")
                    bookCard(title: title, fingerprint: fingerprint)
                }
            } else {
                HistoryUnavailable()
            }
        }
        .confirmationDialog("Clear this book’s reading history?", isPresented: Binding(
            get: { clearing != nil }, set: { if !$0 { clearing = nil } }), titleVisibility: .visible) {
                if let fingerprint = clearing {
                    Button("Clear this book’s history", role: .destructive) {
                        do { try history.clear(book: fingerprint) }
                        catch { clearFailed = true }
                        clearing = nil
                    }
                    .accessibilityIdentifier("confirmBookHistoryClear")
                }
                Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently clears reading and listening time and Ask Leaf counts for this book.")
        }
        .alert("Could not clear this book’s reading history", isPresented: $clearFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func bookCard(title: String, fingerprint: String) -> some View {
        HistoryCard {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Toggle("Leave out", isOn: Binding(get: { history.settings.leftOut.contains(fingerprint) },
                                             set: { history.setLeftOut(fingerprint, $0) }))
                .accessibilityLabel("Leave out \(title)")
                .accessibilityIdentifier("historyLeftOut-\(title)")
                .padding(.top, 6)
            if history.hasHistory(book: fingerprint) {
                Button("Clear this book’s history…", role: .destructive) { clearing = fingerprint }
                    .foregroundStyle(.red).buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("historyClearBook-\(title)")
            }
        }
    }
}
