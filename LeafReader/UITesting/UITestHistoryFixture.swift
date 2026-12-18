#if DEBUG
import Foundation

/// Reading statistics for UI tests: `LEAF_UI_HISTORY_FIXTURE=week` seeds real records for
/// Monday 7 to Sunday 13 December 2026, makes 13 December today and starts the week on
/// Monday. `=noTokens` is the same week with no tokens reported; `=recapOnly` is the same
/// week with no questions, so only its recap is left of Ask Leaf.
///
/// | | Mon | Tue | Wed | Thu | Fri | Sat | Sun | Total |
/// |---|---|---|---|---|---|---|---|---|
/// | Night Ferry, read | 20 | | 15 | | | 20 | | 55 |
/// | Night Ferry, listened | | | | | | | 15 | 15 |
/// | 城南旧事, read | | | | | | 20 | 15 | 35 |
/// | 城南旧事, listened | 10 | | | 20 | | | | 30 |
/// | Day total | 30 | 0 | 15 | 20 | 0 | 40 | 30 | 135 |
/// | Questions, Night Ferry | 2 | | | | | 3 | | 5 |
/// | Questions, 城南旧事 | | | | 1 | | 1 | 2 | 4 |
///
/// - Questions: 8 answered and 1 stopped. Explain 3, Translate 2, Summarize 1, own words 2,
///   shortcut 1. 2 dictated. 5 of the 8 answers searched the book or read a passage.
/// - Recaps: 1, in Night Ferry on Wednesday.
/// - Model: `claude-haiku-5-5`, 96,000 tokens in and 7,000 out, reported for 19 of 21 requests.
/// - Both book cards were first recorded on 7 December and not started here. History is on,
///   since 7 December.
///
/// The read spans use the counting rule's parts on purpose, each landing on whole minutes
/// under the default rule: a quiet page over the cap, a last page that counts and two that
/// do not, and seconds with Ask Leaf open. A larger cap raises Monday's Night Ferry by up to
/// two minutes.
///
/// The books are the library's Night Ferry (`LEAF_UI_PLACES_FIXTURE`) and 城南旧事
/// (`LEAF_UI_COVER_FIXTURE`) when those are seeded, so the screens can link to them;
/// otherwise stand-in fingerprints. Seeded once: a relaunch with the same test ID keeps
/// whatever the test changed since.
enum UITestHistoryFixture {
    static let nightFerry = "fixture-night-ferry"
    static let chengnan = "fixture-chengnan"
    static let model = "claude-haiku-5-5"

    /// The fixture's calendar: Monday first, in the device's time zone.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        return calendar
    }

    /// 13 December 2026 at 20:00, moving on from launch as time passes.
    static func clock(calendar: Calendar) -> () -> Date {
        let anchor = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 20)) ?? Date()
        let launched = Date()
        return { anchor.addingTimeInterval(Date().timeIntervalSince(launched)) }
    }

    static var isActive: Bool { UITesting.value(.historyFixture) != nil }

    @MainActor static func seed(_ store: ReadingHistoryStore, library: LibraryStore) {
        guard let value = UITesting.value(.historyFixture), store.spans.isEmpty, !store.settings.enabled else { return }
        let ferryBook = library.books.first { $0.title == UITestPlacesFixture.nightFerry }
        let chengnanBook = library.books.first { $0.title == "城南旧事" }
        let records = week(nightFerry: ferryBook?.fingerprint ?? nightFerry, chengnan: chengnanBook?.fingerprint ?? chengnan,
                           install: store.install, calendar: store.calendar, tokens: value != "noTokens",
                           ferryAuthor: ferryBook?.author, chengnanAuthor: chengnanBook?.author)
        store.seed(settings: records.settings, cards: records.cards, spans: records.spans,
                   questions: value == "recapOnly" ? [] : records.questions, recaps: records.recaps)
        // The summary reads highlights and their notes from the Library, alongside the history fixture.
        if let ferryBook, ferryBook.annotations.count == 2, let firstRecorded = records.settings.since?.date(in: store.calendar) {
            library.update(ferryBook.id, { book in
                for index in book.annotations.indices { book.annotations[index].createdAt = firstRecorded }
                book.annotations[0].note = "Return to this passage"
                book.annotations.append(BookAnnotation(text: "The harbour lights came on.", locator: "epubcfi(/6/2!/4/4)",
                                                       chapter: "Chapter One", fraction: 0.05, createdAt: firstRecorded))
            }, immediately: true)
        }
    }

    struct Records {
        var settings: HistorySettings
        var cards: [HistoryBookCard]
        var spans: [ReadingSpan]
        var questions: [QuestionRecord]
        var recaps: [RecapCount]
    }

    /// The fixture's records, also used by the unit tests.
    static func week(nightFerry ferry: String = nightFerry, chengnan: String = chengnan, install: UUID, calendar: Calendar,
                     tokens: Bool = true, ferryAuthor: String? = nil, chengnanAuthor: String? = nil) -> Records {
        let first = LocalDay(year: 2026, month: 12, day: 7)
        func day(_ date: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: date) }
        func at(_ date: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: date, hour: hour, minute: minute)) ?? Date()
        }
        var sittings: [String: UUID] = [:]
        func span(_ book: String, _ mode: HistoryMode, _ date: Int, _ hour: Int, _ minute: Int, seconds: Double,
                  askLeaf: Double = 0, turns: Int = 0, quiet: [QuietInterval] = [], lastPage: LastPage? = nil,
                  end: SpanEnd, sitting: String? = nil) -> ReadingSpan {
            let start = at(date, hour, minute)
            let key = sitting ?? UUID().uuidString
            let id = sittings[key] ?? UUID()
            sittings[key] = id
            return ReadingSpan(id: UUID(), sitting: id, book: book, mode: mode, install: install, start: start, day: day(date),
                               utcOffset: calendar.timeZone.secondsFromGMT(for: start), seconds: seconds, askLeafSeconds: askLeaf,
                               turns: turns, quiet: quiet, lastPage: lastPage, from: HistoryPlace(progress: 0.3, locator: nil, page: nil),
                               to: HistoryPlace(progress: 0.32, locator: nil, page: nil), end: end)
        }
        let spans = [
            // Monday: Night Ferry read 20 = 17 min with a five-minute page (two over the cap) + 4 min and a counted last page of 1 min.
            span(ferry, .read, 7, 19, 30, seconds: 1020, turns: 12, quiet: [QuietInterval(offset: 300, length: 300)], end: .jump, sitting: "mon"),
            span(ferry, .read, 7, 19, 48, seconds: 240, turns: 4,
                 lastPage: LastPage(visibleSeconds: 150, sittingTurns: 16, medianPageSeconds: 60), end: .closed, sitting: "mon"),
            // Monday: 城南旧事 listened 10.
            span(chengnan, .listened, 7, 8, 10, seconds: 600, end: .listenStopped),
            // Wednesday: Night Ferry read 15 = 16 min less 1 with Ask Leaf open; the last page does not count after two turns.
            span(ferry, .read, 9, 21, 5, seconds: 960, askLeaf: 60, turns: 2,
                 lastPage: LastPage(visibleSeconds: 90, sittingTurns: 2, medianPageSeconds: 50), end: .closed),
            // Thursday: 城南旧事 listened 20, over a pause.
            span(chengnan, .listened, 10, 7, 40, seconds: 700, end: .listenStopped, sitting: "thu"),
            span(chengnan, .listened, 10, 7, 53, seconds: 500, end: .listenStopped, sitting: "thu"),
            // Saturday: Night Ferry read 20, left in the background with no last page.
            span(ferry, .read, 12, 10, 0, seconds: 1200, turns: 18, end: .background),
            // Saturday: 城南旧事 read 20 = 19.5 min + a last page of 45 s, rounded.
            span(chengnan, .read, 12, 15, 0, seconds: 1170, turns: 20,
                 lastPage: LastPage(visibleSeconds: 400, sittingTurns: 20, medianPageSeconds: 45), end: .closed),
            // Sunday: 城南旧事 read 15; the last page does not count after an idle end.
            span(chengnan, .read, 13, 9, 30, seconds: 900, turns: 14,
                 lastPage: LastPage(visibleSeconds: 200, sittingTurns: 14, medianPageSeconds: 70), end: .idle),
            // Sunday: Night Ferry listened 15.
            span(ferry, .listened, 13, 18, 0, seconds: 900, end: .listenStopped)
        ]

        func attempt(_ requests: Int, _ reported: Int, _ input: Int?, _ output: Int?, seconds: Double = 6) -> QuestionRecord.Attempt {
            QuestionRecord.Attempt(provider: "claude", model: model, seconds: seconds, requests: requests,
                                   reported: tokens ? reported : 0, input: tokens ? input : nil, output: tokens ? output : nil)
        }
        func question(_ book: String, _ date: Int, _ asked: QuestionRecord.Asked, _ outcome: QuestionRecord.Outcome,
                      dictated: Bool = false, tools: [String: Int] = [:], progress: Int, _ attempts: [QuestionRecord.Attempt]) -> QuestionRecord {
            QuestionRecord(id: UUID(), install: install, day: day(date), book: book, entry: .reader, progress: progress, asked: asked,
                           dictated: dictated, outcome: outcome, tools: tools, attempts: attempts)
        }
        let questions = [
            question(ferry, 7, .explain, .answered, tools: ["search_book": 1], progress: 30, [attempt(2, 2, 9000, 700)]),
            question(ferry, 7, .translate, .answered, progress: 30, [attempt(1, 1, 6000, 500)]),
            question(ferry, 12, .explain, .answered, dictated: true, tools: ["read_passage": 2], progress: 45, [attempt(3, 3, 14000, 900)]),
            question(ferry, 12, .ownWords, .answered, tools: ["search_book": 1, "read_passage": 1], progress: 45, [attempt(3, 2, 13000, 800)]),
            question(ferry, 12, .summarize, .stopped, progress: 45, [attempt(1, 0, nil, nil, seconds: 2)]),
            question(chengnan, 10, .translate, .answered, progress: 20, [attempt(1, 1, 7000, 600)]),
            question(chengnan, 12, .explain, .answered, tools: ["search_book": 1], progress: 25,
                     [attempt(1, 1, 5000, 100, seconds: 3), attempt(2, 2, 11000, 900)]),
            question(chengnan, 13, .ownWords, .answered, dictated: true, tools: ["list_chapters": 1], progress: 30, [attempt(3, 3, 15000, 1200)]),
            question(chengnan, 13, .shortcut, .answered, tools: ["read_passage": 1], progress: 30, [attempt(4, 4, 16000, 1300)])
        ]
        let cards = [
            HistoryBookCard(fingerprint: ferry, title: UITestPlacesFixture.nightFerry, author: ferryAuthor ?? "Aiko Maren", format: .epub,
                            language: nil, firstRecorded: first, startedHere: false),
            HistoryBookCard(fingerprint: chengnan, title: "城南旧事", author: chengnanAuthor ?? "林海音", format: .txt,
                            language: nil, firstRecorded: first, startedHere: false)
        ]
        var settings = HistorySettings()
        settings.enabled = true
        settings.offerAnswered = true
        settings.since = first
        return Records(settings: settings, cards: cards, spans: spans, questions: questions,
                       recaps: [RecapCount(day: day(9), book: ferry, count: 1)])
    }
}
#endif
