import SwiftUI

struct AskLeafHistoryView: View {
    @ObservedObject var model: ReadingStatisticsModel
    @EnvironmentObject private var library: LibraryStore
    @State private var showsTokens = false
    private static let ways: [QuestionRecord.Asked] = [.explain, .translate, .summarize, .ownWords, .shortcut, .other]

    var body: some View {
        HistoryPage(title: "Ask Leaf") {
            if model.history.isAvailable {
                let week = model.askLeaf
                let calendar = model.history.calendar
                HistoryWeekHeading(range: ReadingHistoryWording.week(week.days, calendar: calendar),
                                   total: ReadingHistoryWording.questions(week.total), detail: outcomes(week))
                HistoryWeekChart(days: week.days, calendar: calendar, questions: true)
                // A week can hold recaps and no question: then only what Leaf did has something to say.
                if week.total > 0 {
                    booksCard(week.books, calendar: calendar)
                    askedCard(week)
                }
                activityCard(week)
                if week.total > 0 { tokensCard(week.models) }
                Text("No question or answer text is kept here. Leaf keeps the counts, how each question was asked, the tools and model used, and timing. Clearing a chat keeps these. Clear reading history removes them.")
                    .font(.footnote).historySecondaryForeground()
            } else {
                HistoryUnavailable()
            }
        }
    }

    private func outcomes(_ week: AskLeafWeek) -> String {
        var values = [ReadingHistoryWording.activeDays(week.days.filter { $0.questions > 0 }.count, outOf: 7)]
        if week.answered > 0 { values.append(String(localized: "\(week.answered) answered")) }
        if week.cutShort > 0 { values.append(String(localized: "\(week.cutShort) cut short")) }
        if week.failed > 0 { values.append(String(localized: "\(week.failed) failed")) }
        if week.stopped > 0 { values.append(String(localized: "\(week.stopped) stopped")) }
        if week.unresolved > 0 { values.append(String(localized: "\(week.unresolved) unresolved")) }
        return values.joined(separator: " · ")
    }

    private func booksCard(_ books: [AskLeafBook], calendar: Calendar) -> some View {
        HistoryCard {
            HistoryHeading(title: "By book")
            ForEach(books.indices, id: \.self) { index in
                let entry = books[index]
                let book = entry.card.flatMap { card in library.books.first { $0.fingerprint == card.fingerprint } }
                Divider()
                HistoryBookRow(card: entry.card, book: book,
                               detail: ReadingHistoryWording.questionDays(entry.days, calendar: calendar),
                               trailing: entry.days.reduce(0) { $0 + $1.questions }.formatted())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("historyQuestionsByBook-\(entry.card?.title ?? "outside")")
            }
        }
    }

    private func askedCard(_ week: AskLeafWeek) -> some View {
        HistoryCard {
            HistoryHeading(title: "How you asked")
            ForEach(Self.ways.filter { week.asked[$0, default: 0] > 0 }, id: \.self) { way in
                Divider()
                HistoryPair {
                    Text(wayLabel(way))
                } trailing: {
                    Text(week.asked[way, default: 0].formatted())
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("historyAsked-\(way.rawValue)")
            }
            Text("\(week.dictated) of the \(week.total) used Leaf dictation.")
                .font(.footnote).historySecondaryForeground().padding(.top, 8)
        }
    }

    private func wayLabel(_ way: QuestionRecord.Asked) -> LocalizedStringKey {
        switch way {
        case .explain: "Explain"
        case .translate: "Translate"
        case .summarize: "Summarize"
        case .ownWords: "In your own words"
        case .shortcut: "Your shortcuts"
        case .other: "Other"
        }
    }

    private func activityCard(_ week: AskLeafWeek) -> some View {
        HistoryCard {
            HistoryHeading(title: "What Leaf did")
            if week.answered > 0 {
                Text("For \(week.searchedOrRead) of \(week.answered) answers, Leaf searched the book or read a passage.")
                    .font(.subheadline).padding(.bottom, 6)
            }
            Text(week.recaps == 1 ? "1 recap this week, counted apart from your questions."
                 : "\(week.recaps) recaps this week, counted apart from your questions.")
                .font(.subheadline).historySecondaryForeground()
        }
    }

    private func tokensCard(_ models: [ModelTokens]) -> some View {
        HistoryCard {
            DisclosureGroup(isExpanded: $showsTokens) {
                if showsTokens {
                    if models.isEmpty {
                        Text("Not reported").font(.subheadline).historySecondaryForeground().padding(.top, 8)
                    }
                    ForEach(models, id: \.model) { entry in
                        Divider().padding(.top, 8)
                        HistoryPair {
                            Text("Model")
                        } trailing: {
                            Text(entry.model).historySecondaryForeground()
                        }
                        Divider()
                        HistoryPair {
                            Text("Tokens in · out")
                        } trailing: {
                            if entry.input == nil && entry.output == nil {
                                Text("Not reported").historySecondaryForeground()
                            } else {
                                Text(ReadingHistoryWording.tokens(entry.input) + " · " + ReadingHistoryWording.tokens(entry.output))
                                    .historySecondaryForeground()
                            }
                        }
                        Text("Reported for \(entry.reported) of \(entry.requests) model requests.")
                            .font(.footnote).historySecondaryForeground()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Your provider bills you directly.").font(.footnote).historySecondaryForeground()
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
            } label: {
                Text("Model and tokens").font(.headline).foregroundStyle(.primary).frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("historyModelTokens")
            }
        }
    }
}
