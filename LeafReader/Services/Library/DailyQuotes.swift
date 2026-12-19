import SwiftUI

extension DailyQuoteChoice {
    /// Synced (`SyncedSettings.keys`). Nothing is saved until the reader chooses, so a new
    /// device's first sync cannot undo a choice made elsewhere.
    static let defaultsKey = "library.dailyQuote"
}

/// A calendar day where the reader is. Open details keep the one they were opened on.
struct DailyQuoteMoment: Equatable, Identifiable {
    let date: Date
    let timeZone: TimeZone
    let day: PortionDay

    init(_ date: Date, in timeZone: TimeZone) {
        self.date = date
        self.timeZone = timeZone
        day = PortionDay(date, in: timeZone)
    }

    var id: String { "\(day.year)-\(day.month)-\(day.day) \(timeZone.identifier)" }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    /// When the next day begins, also on a day of 23 or 25 hours.
    var end: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateInterval(of: .day, for: date)?.end ?? date.addingTimeInterval(3600)
    }
}

/// The quotes Leaf carries and the date on this device. Looking one up reads the app and the
/// clock, and nothing else: no request, no record.
struct DailyQuotes {
    var collection: DailyQuoteCollection
    var now: () -> Date = Date.init
    var timeZone: () -> TimeZone = { .current }

    var today: DailyQuoteMoment { DailyQuoteMoment(now(), in: timeZone()) }

    /// Nothing with Off, and on the days of an empty slot: the Library's greeting shows then.
    func quote(_ choice: DailyQuoteChoice, on moment: DailyQuoteMoment) -> DailyQuote? {
        DailyQuotePick(choice, on: moment.date, in: moment.timeZone).flatMap { collection[$0] }
    }

    static let bundled: DailyQuotes = {
        #if DEBUG
        if let fixture = uiTest { return fixture }
        #endif
        return DailyQuotes(collection: DailyQuoteCollection(contentsOf: file))
    }()

    static var file: URL? { Bundle.main.url(forResource: "quotes", withExtension: "json", subdirectory: "DailyQuotes") }

    #if DEBUG
    /// `LEAF_UI_DAILY_QUOTES` is a whole collection as JSON, or "none" for a missing one.
    /// `LEAF_UI_DAILY_QUOTE_CLOCK`, such as "2027-01-01T23:59:50", is the local time at launch; it
    /// moves on as time passes.
    private static var uiTest: DailyQuotes? {
        let collection = UITesting.value(.dailyQuotes).map { DailyQuoteCollection(data: Data($0.utf8)) }
        let clock = UITesting.value(.dailyQuoteClock).flatMap { text -> Date? in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            return formatter.date(from: text)
        }
        guard collection != nil || clock != nil else { return nil }
        var quotes = DailyQuotes(collection: collection ?? DailyQuoteCollection(contentsOf: file))
        if let clock {
            let launch = Date()
            quotes.now = { clock.addingTimeInterval(Date().timeIntervalSince(launch)) }
        }
        return quotes
    }
    #endif
}

extension EnvironmentValues {
    @Entry var dailyQuotes = DailyQuotes.bundled
}

/// The way from a quote to its book. There is none unless it is clear which book is meant.
enum DailyQuoteBook: Equatable {
    case open(UUID)
    /// Searches Z-Library, so only for a book whose record allows it, and only after a tap.
    case find(query: String)

    static func row(for quote: DailyQuote, in books: [Book], isDownloaded: (Book) -> Bool) -> Self? {
        guard let wanted = quote.book, quote.kind != .speech, quote.kind != .interview else { return nil }
        let title = simplified(wanted.title), author = simplified(wanted.author)
        let sameTitle = books.filter { CoverMatching.sameTitle(simplified($0.title), title, chinese: quote.language == .chinese) }
        let matches = sameTitle.filter { CoverMatching.sameAuthor(simplified($0.author), author) }
        // The same title with no author to go by may be this book or another one.
        guard !sameTitle.contains(where: { CoverQuery.isUnknownAuthor($0.author) }) else { return nil }
        if let match = matches.first { return matches.count == 1 && isDownloaded(match) ? .open(match.id) : nil }
        return wanted.findInDiscover ? .find(query: "\(wanted.title) \(wanted.author)") : nil
    }

    private static func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }
}
