import Foundation

/// What Leaf writes around a quote: labels in the language of the device, and names, titles and
/// notes as the record has them, in the quote's own language.
struct DailyQuoteWording {
    let quote: DailyQuote
    /// Where the labels come from, and the locale that writes the dates.
    var bundle: Bundle = .main
    var locale: Locale = .current

    struct Row: Equatable, Identifiable {
        let id: String
        let label: String
        let value: String
        var isTitle = false
        /// The value is the quote's own text, and VoiceOver reads it in that language.
        var isQuoted = true
    }

    static func localized(_ key: String, _ bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: key, value: nil, table: nil)
    }
    private func localized(_ key: String) -> String { Self.localized(key, bundle) }
    private func localized(_ key: String, _ values: CVarArg...) -> String { String(format: localized(key), arguments: values) }

    // MARK: The credit

    /// A real title, and not the occasion of a speech or an interview.
    private static let titled: Set<DailyQuote.Kind> = [.book, .essay, .poem, .play, .article]
    private var hasTitle: Bool { quote.kind.map(Self.titled.contains) ?? false }
    /// English titles are in italics, where text can have them.
    var isItalic: Bool { hasTitle && quote.language == .english }

    var work: String { hasTitle ? title(quote.work) : quote.work }

    /// Chinese puts a title in 《》. Many records have it already.
    func title(_ text: String) -> String {
        quote.language == .chinese && !text.contains("《") ? "《\(text)》" : text
    }

    /// Between the person and the work: 《 brings its own space on its left.
    var separator: String { work.hasPrefix("《") ? " ·" : " · " }

    // MARK: The details

    var rows: [Row] {
        var rows: [Row] = []
        func add(_ id: String, _ value: String?, isTitle: Bool = false) {
            guard let value, !value.isEmpty else { return }
            rows.append(Row(id: id, label: localized("quote.\(id)"), value: value, isTitle: isTitle))
        }
        // Chinese records also name the real people a history quotes, who are no characters.
        add("speaker", quote.speaker.map { quote.language == .english ? localized("quote.character", $0) : $0 })
        switch quote.kind {
        case .speech?:
            add("from", work)
            add("where", joined([quote.venue, quote.place]))
        default:
            add("from", joined([work, quote.venue]), isTitle: isItalic && quote.venue == nil)
            add("where", quote.place)
        }
        if let date = quote.date {
            let known = Self.dateKeys.contains(date.means.rawValue)
            rows.append(Row(id: "date", label: localized(known ? "quote.date.\(date.means.rawValue)" : "quote.date"), value: text(date), isQuoted: false))
        }
        add("edition", edition)
        return rows
    }

    private var edition: String? {
        guard let edition = quote.edition else { return nil }
        return joined([edition.title, edition.page.map { localized("quote.page", $0) }, edition.time.map { localized("quote.time", $0) }])
    }

    /// What is there, once each: some titles already name their occasion.
    private func joined(_ parts: [String?]) -> String? {
        let parts = parts.compactMap { $0 }
        let kept = parts.enumerated().filter { index, part in !parts[..<index].contains { $0.localizedCaseInsensitiveContains(part) } }
        return kept.isEmpty ? nil : kept.map(\.element).joined(separator: quote.language == .chinese ? "，" : ", ")
    }

    // MARK: Dates

    private static let dateKeys: Set<String> = ["firstPublished", "published", "firstPerformed", "written", "spoken", "interviewed", "broadcast"]

    /// "1854", "June 10, 1963", "about 1790" or "240 BC", always in the Gregorian calendar.
    func text(_ date: DailyQuote.SourceDate) -> String {
        let text: String
        if date.year < 0 {
            text = localized("quote.date.bc", String(-date.year))
        } else if let month = date.month {
            text = Self.formatted(PortionDay(year: date.year, month: month, day: date.day ?? 1), date.day == nil ? "yMMMM" : "yMMMMd", locale)
        } else {
            text = localized("quote.date.year", String(date.year))
        }
        return date.about == true ? localized("quote.date.about", text) : text
    }

    /// The heading of the details: "Tuesday, January 19".
    static func heading(_ day: PortionDay, locale: Locale = .current) -> String { formatted(day, "EEEEMMMMd", locale) }

    private static func formatted(_ day: PortionDay, _ template: String, _ locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: day.noon)
    }

    // MARK: Share

    /// The line and its credit in one language, the quote's own, as plain text. No link and no
    /// word about Leaf.
    static func shared(_ quote: DailyQuote) -> String {
        let bundle = Bundle.main.url(forResource: quote.language.rawValue, withExtension: "lproj").flatMap(Bundle.init) ?? .main
        return DailyQuoteWording(quote: quote, bundle: bundle, locale: Locale(identifier: quote.language.rawValue)).shared
    }

    private var shared: String {
        let source: String
        if let speaker = quote.speaker {
            source = localized("quote.share.character", quote.person.name, speaker, work)
        } else if quote.language == .chinese {
            source = quote.person.name + (work.hasPrefix("《") ? "" : "，") + (joined([work, quote.venue]) ?? work)
        } else {
            source = joined([quote.person.name + ", " + work, quote.venue]) ?? quote.person.name
        }
        let date = quote.date.map { date in
            let known = Self.dateKeys.contains(date.means.rawValue)
            return known ? localized("quote.share.\(date.means.rawValue)", text(date)) : text(date)
        }
        return quote.words + "\n" + localized("quote.share.dash") + (date.map { localized("quote.share.dated", source, $0) } ?? source)
    }

    // MARK: VoiceOver

    /// "Quote of the day", the whole line, the person and the work. The quote's words carry their
    /// language, so a Chinese line is read by a Chinese voice on an English device.
    var spoken: AttributedString {
        AttributedString(localized("quote.title") + ". ") + inItsLanguage("\(quote.words) \(quote.person.name), \(work)")
    }

    func inItsLanguage(_ text: String) -> AttributedString {
        var text = AttributedString(text)
        text.languageIdentifier = quote.language.rawValue
        return text
    }
}
