import Foundation

/// What the reader wants to see on the Library: one language, both in turn, or no quote.
enum DailyQuoteChoice: String, CaseIterable {
    case both, english, chinese, off
}

/// The language a quote was written or said in. Quotes are never translated.
enum DailyQuoteLanguage: String, CaseIterable, Decodable {
    case english = "en", chinese = "zh-Hans"
}

/// The quote for a date: a language and a numbered place in that language's order.
///
/// It depends on nothing but the choice and the calendar date, so two devices with the same
/// date, choice and collection show the same line. It counts Gregorian calendar days, whatever
/// calendar the device uses, and never hours.
struct DailyQuotePick: Hashable {
    let language: DailyQuoteLanguage
    /// 1 to `slotsPerLanguage`.
    let slot: Int

    static let slotsPerLanguage = 183
    private static let firstDay = PortionDay(year: 2027, month: 1, day: 1)

    init(language: DailyQuoteLanguage, slot: Int) {
        self.language = language
        self.slot = slot
    }

    /// Nothing when the choice is Off.
    init?(_ choice: DailyQuoteChoice, on date: Date, in timeZone: TimeZone) {
        let day = Self.firstDay.days(to: PortionDay(date, in: timeZone))
        switch choice {
        case .english:
            self.init(language: .english, slot: Self.position(of: day, in: Self.slotsPerLanguage) + 1)
        case .chinese:
            self.init(language: .chinese, slot: Self.position(of: day, in: Self.slotsPerLanguage) + 1)
        case .both:
            let position = Self.position(of: day, in: 2 * Self.slotsPerLanguage)
            self.init(language: position.isMultiple(of: 2) ? .english : .chinese, slot: position / 2 + 1)
        case .off:
            return nil
        }
    }

    /// Where a day falls in a cycle, from 0. Swift's remainder is negative for days before the first.
    private static func position(of day: Int, in cycle: Int) -> Int {
        let remainder = day % cycle
        return remainder < 0 ? remainder + cycle : remainder
    }
}
