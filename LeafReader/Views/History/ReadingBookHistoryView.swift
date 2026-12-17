import SwiftUI

struct ReadingBookHistoryView: View {
    @EnvironmentObject private var history: ReadingHistoryStore
    let fingerprint: String
    var day: LocalDay?
    let onOpenBook: (UUID) -> Void

    var body: some View {
        ReadingBookHistoryPage(history: history, bookCard: { history.cards[$0] }, fingerprint: fingerprint, day: day, onOpenBook: onOpenBook)
    }
}

private struct ReadingBookHistoryPage: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @StateObject private var model: ReadingStatisticsModel
    let bookCard: (String) -> HistoryBookCard?
    let fingerprint: String
    let day: LocalDay?
    let onOpenBook: (UUID) -> Void

    init(history: any ReadingHistoryQuerying, bookCard: @escaping (String) -> HistoryBookCard?, fingerprint: String, day: LocalDay?, onOpenBook: @escaping (UUID) -> Void) {
        _model = StateObject(wrappedValue: ReadingStatisticsModel(history: history))
        self.bookCard = bookCard
        self.fingerprint = fingerprint
        self.day = day
        self.onOpenBook = onOpenBook
    }

    var body: some View {
        HistoryPage(title: "Reading history") {
            if !model.history.isAvailable {
                HistoryUnavailable()
            } else {
                let week = model.week
                let entry = week.books.first { $0.id == fingerprint }
                let card = bookCard(fingerprint) ?? entry?.card
                let book = library.books.first { $0.fingerprint == fingerprint }
                let days = (entry?.days ?? []).filter { day == nil || $0.day == day }
                let read = days.reduce(0) { $0 + $1.read }
                let listened = days.reduce(0) { $0 + $1.listened }
                let questions = days.reduce(0) { $0 + $1.questions }
                let calendar = model.history.calendar
                header(card, book: book)
                if let day {
                    HistoryHeading(title: LocalizedStringKey(ReadingHistoryWording.date(day, calendar: calendar, template: "EEEE d MMMM")))
                    Text(ReadingHistoryWording.duration(minutes: read + listened)).font(.system(.largeTitle, design: .serif))
                        .accessibilityIdentifier("historyTotal")
                } else {
                    HistoryWeekHeading(range: ReadingHistoryWording.week(week.days, calendar: calendar),
                                       total: ReadingHistoryWording.duration(minutes: read + listened),
                                       detail: ReadingHistoryWording.activeDays(days.filter { $0.total > 0 }.count))
                }
                HistoryLegend(read: read, listened: listened)
                if read + listened > 0 || questions > 0 {
                    breakdown(days, questions: questions, calendar: calendar)
                } else {
                    HistoryCard {
                        Text("No reading or listening recorded in this period.").historySecondaryForeground()
                    }
                }
                if let card {
                    let first = ReadingHistoryWording.date(card.firstRecorded, calendar: calendar, template: "d MMM")
                    Text(card.startedHere ? "Started on \(first)." : "First recorded on \(first). Reading before that was not recorded.")
                        .font(.footnote).historySecondaryForeground()
                }
                if let book {
                    Button("Continue reading") { onOpenBook(book.id) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        .foregroundStyle(theme.onAccent)
                        .accessibilityIdentifier("continueFromReadingHistory")
                }
            }
        }
    }

    private func header(_ card: HistoryBookCard?, book: Book?) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        return layout {
            HistoryStoredCover(card: card, book: book, width: 64)
            VStack(alignment: .leading, spacing: 4) {
                let title = book?.title ?? card?.title ?? ""
                Text(title.isEmpty ? String(localized: "Removed book") : title)
                    .font(.system(.title, design: .serif)).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("historyBookTitle")
                if let author = book?.author ?? card?.author, !author.isEmpty {
                    Text(author).font(.subheadline).historySecondaryForeground()
                }
                if let book {
                    let progress = book.progress.formatted(.percent.precision(.fractionLength(0)))
                    let highlights = ReadingHistoryWording.highlights(book.annotations.count)
                    Text("Currently at \(progress) · \(highlights)").font(.footnote).historySecondaryForeground()
                        .padding(.top, 3)
                }
            }
        }.padding(.bottom, 3)
    }

    private func breakdown(_ days: [DayMinutes], questions: Int, calendar: Calendar) -> some View {
        HistoryCard {
            ForEach(days.filter { $0.total > 0 }) { cell in
                let label = ReadingHistoryWording.date(cell.day, calendar: calendar, template: "EEE d MMM")
                HistoryPair {
                    Text(label)
                } trailing: {
                    VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                        if cell.read > 0 {
                            let time = ReadingHistoryWording.duration(minutes: cell.read)
                            HistoryModeLabel(mode: .read, text: String(localized: "\(time) reading"))
                        }
                        if cell.listened > 0 {
                            let time = ReadingHistoryWording.duration(minutes: cell.listened)
                            HistoryModeLabel(mode: .listened, text: String(localized: "\(time) listening"))
                        }
                    }
                }
                Divider()
            }
            let questionDays = ReadingHistoryWording.questionDays(days, calendar: calendar)
            HistoryPair {
                Text("Ask Leaf")
            } trailing: {
                Text([ReadingHistoryWording.questions(questions), questionDays].filter { !$0.isEmpty }.joined(separator: " · "))
                    .historySecondaryForeground()
            }
        }
    }
}
