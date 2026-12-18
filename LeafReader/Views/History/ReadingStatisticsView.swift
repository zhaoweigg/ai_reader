import SwiftUI

struct ReadingStatisticsView: View {
    @EnvironmentObject private var history: ReadingHistoryStore
    let onOpenBook: (UUID) -> Void

    var body: some View {
        ReadingStatisticsWeek(history: history, onOpenBook: onOpenBook)
    }
}

private struct ReadingStatisticsWeek: View {
    @Environment(\.leafTheme) private var theme
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var model: ReadingStatisticsModel
    @State private var selected: LocalDay?
    @State private var showWeekGoal = false
    @AppStorage(WeekGoal.defaultsKey) private var weekGoalData: Data?
    @AppStorage(PortionSettings.showPaceKey) private var showGoalPace = true
    let onOpenBook: (UUID) -> Void
    private var weekGoal: WeekGoal? { WeekGoal.load(weekGoalData) }

    init(history: any ReadingHistoryQuerying, onOpenBook: @escaping (UUID) -> Void) {
        _model = StateObject(wrappedValue: ReadingStatisticsModel(history: history))
        self.onOpenBook = onOpenBook
    }

    var body: some View {
        HistoryPage(title: "Reading statistics") {
            if !model.history.isAvailable {
                HistoryUnavailable()
            } else if !model.history.settings.enabled {
                ReadingHistoryOffer(history: model.history, allowsDecline: false)
            } else {
                let week = model.week
                let calendar = model.history.calendar
                HistoryPair {
                    HistoryWeekHeading(range: ReadingHistoryWording.week(week.days, calendar: calendar),
                                       total: ReadingHistoryWording.duration(minutes: week.total),
                                       detail: ReadingHistoryWording.activeDays(week.activeDays, outOf: 7))
                } trailing: {
                    if weekGoal == nil {
                        Button { showWeekGoal = true } label: {
                            Text("Set weekly goal").font(.subheadline)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(theme.accent)
                        .accessibilityIdentifier("weekGoalEdit")
                    }
                }
                HistoryLegend(read: week.read, listened: week.listened)
                if let weekGoal {
                    WeekGoalCard(goal: weekGoal, week: week, history: model.history, showPace: showGoalPace) {
                        showWeekGoal = true
                    }
                }
                HistoryWeekChart(days: week.days, calendar: calendar, selected: selected) { day in
                    selected = selected == day ? nil : day
                }
                if let day = week.days.first(where: { $0.day == selected }) {
                    dayCard(day, books: week.books, calendar: calendar)
                }
                booksCard(week.books)
                if week.questions > 0 || week.recaps > 0 {
                    askLeafLink(week)
                }
                libraryCard(model.libraryFacts(library.books, during: week.days))
                footer(week.since, calendar: calendar)
            }
        }
        .sheet(isPresented: $showWeekGoal) { WeekGoalSheet(history: model.history, goal: weekGoal) }
    }

    private func booksCard(_ books: [BookWeek]) -> some View {
        HistoryCard {
            HistoryHeading(title: "Books this week")
            if books.isEmpty {
                Text("No reading or listening recorded this week.").font(.subheadline).historySecondaryForeground()
            }
            ForEach(books) { book in
                Divider()
                bookLink(book, day: nil)
            }
        }
    }

    private func dayCard(_ day: DayMinutes, books: [BookWeek], calendar: Calendar) -> some View {
        HistoryCard(outlined: true) {
            let date = ReadingHistoryWording.date(day.day, calendar: calendar, template: "EEEE d MMMM")
            let time = ReadingHistoryWording.duration(minutes: day.total)
            (Text(date).fontWeight(.semibold) + Text(" · \(time)").foregroundColor(theme.foreground.opacity(0.76)))
                .font(.headline)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("historySelectedDay")
            let matching = books.compactMap { book in
                book.days.first { $0.day == day.day }.map { BookWeek(card: book.card, days: [$0]) }
            }.sorted {
                let lhs = $0.read + $0.listened
                let rhs = $1.read + $1.listened
                return lhs == rhs ? $0.questions > $1.questions : lhs > rhs
            }
            if matching.isEmpty && day.questions == 0 {
                Text("No activity recorded on this day.").font(.subheadline).historySecondaryForeground()
            }
            ForEach(matching) { book in
                Divider()
                bookLink(book, day: day.day)
            }
            let outside = day.questions - matching.reduce(0) { $0 + $1.questions }
            if outside > 0 {
                Divider()
                HistoryPair {
                    Text("Outside a book")
                } trailing: {
                    Text(ReadingHistoryWording.asked(outside)).historySecondaryForeground()
                }
            }
        }
    }

    private func bookLink(_ book: BookWeek, day: LocalDay?) -> some View {
        let cell = book.days.first { $0.day == day }
        let read = cell?.read ?? book.read
        let listened = cell?.listened ?? book.listened
        let questions = cell?.questions ?? book.questions
        let modes = ReadingHistoryWording.modes(read: read, listened: listened)
        let detail = [modes, (day != nil || modes.isEmpty) && questions > 0 ? ReadingHistoryWording.asked(questions) : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let libraryBook = library.books.first { $0.fingerprint == book.id }
        return NavigationLink {
            ReadingBookHistoryView(fingerprint: book.id, day: day, onOpenBook: onOpenBook)
        } label: {
            HistoryBookRow(card: book.card, book: libraryBook, detail: detail,
                           trailing: day == nil && read + listened > 0 ? ReadingHistoryWording.duration(minutes: read + listened) : nil,
                           chevron: day != nil, mode: day == nil || (read > 0 && listened > 0) ? nil
                           : listened > 0 ? .listened : read > 0 ? .read : nil)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier((day == nil ? "historyWeekBook-" : "historyDayBook-") + book.card.title)
    }

    private func askLeafLink(_ week: WeekSummary) -> some View {
        let questionCount = week.questions > 0 ? ReadingHistoryWording.questions(week.questions) : ReadingHistoryWording.recaps(week.recaps)
        let books = week.books.filter { $0.questions > 0 }.count
        let detail = books > 0 ? questionCount + " · " + ReadingHistoryWording.books(books) : questionCount
        return NavigationLink {
            AskLeafHistoryView(model: model)
        } label: {
            HistoryCard {
                HistoryPair {
                    Text("Ask Leaf").font(.headline)
                } trailing: {
                    HStack(spacing: 6) {
                        Text(detail).historySecondaryForeground()
                        Image(systemName: "chevron.right").font(.caption).historySecondaryForeground()
                            .accessibilityHidden(true)
                    }.layoutPriority(1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("openAskLeafHistory")
    }

    private func libraryCard(_ facts: HistoryLibraryFacts) -> some View {
        HistoryCard {
            HistoryHeading(title: "From your library")
            let highlights = ReadingHistoryWording.highlights(facts.highlights)
            if facts.highlights == 0 {
                Text("No highlights saved this week.").font(.subheadline).historySecondaryForeground()
            } else if facts.notes == 1 {
                Text("\(highlights) saved this week, 1 of them has a note now.").font(.subheadline).historySecondaryForeground()
            } else {
                Text("\(highlights) saved this week, \(facts.notes) of them have notes now.").font(.subheadline).historySecondaryForeground()
            }
            switch facts.finished {
            case 0: Text("No book finished.").font(.subheadline).historySecondaryForeground()
            case 1: Text("1 book finished.").font(.subheadline).historySecondaryForeground()
            default: Text("\(facts.finished) books finished.").font(.subheadline).historySecondaryForeground()
            }
        }
    }

    private func footer(_ since: LocalDay?, calendar: Calendar) -> some View {
        HistoryPair {
            VStack(alignment: .leading, spacing: 3) {
                if let since {
                    let date = ReadingHistoryWording.date(since, calendar: calendar, template: "d MMM")
                    Text("Estimated · Since \(date)")
                } else {
                    Text("Estimated")
                }
                Text("On \(ReadingHistoryWording.device) and in its backup")
            }.historySecondaryForeground()
        } trailing: {
            NavigationLink("How it is counted") {
                HistoryPage(title: "How it is counted") { ReadingHistoryCountingCard() }
            }.foregroundStyle(theme.accent)
        }.font(.footnote)
    }
}

struct HistoryUnavailable: View {
    var body: some View {
        ContentUnavailableView("Reading history unavailable", systemImage: "clock",
                               description: Text("Try again when your device is unlocked or after updating Leaf."))
    }
}

struct HistoryBookRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let card: HistoryBookCard?
    let book: Book?
    let detail: String
    var trailing: String?
    var chevron = false
    var mode: HistoryMode?

    var body: some View {
        HStack(spacing: 12) {
            if !textSize.isAccessibilitySize, card != nil || book != nil {
                HistoryStoredCover(card: card, book: book)
            }
            HistoryPair {
                VStack(alignment: .leading, spacing: 3) {
                    if let title = book?.title ?? card?.title, !title.isEmpty {
                        Text(title).font(.system(.body, design: .serif))
                    } else if card != nil {
                        Text("Removed book").font(.system(.body, design: .serif))
                    } else {
                        Text("Outside a book")
                    }
                    if !detail.isEmpty {
                        if let mode {
                            HistoryModeLabel(mode: mode, text: detail)
                                .font(.subheadline).historySecondaryForeground()
                        } else {
                            Text(detail).font(.subheadline).historySecondaryForeground()
                        }
                    }
                }
            } trailing: {
                if let trailing { Text(trailing).font(.subheadline.weight(.semibold)).fixedSize() }
                if chevron {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .historySecondaryForeground().accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}
