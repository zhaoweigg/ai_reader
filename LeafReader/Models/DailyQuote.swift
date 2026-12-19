import Foundation

/// One quote with its source, as `docs/daily-quotes.md` describes it. Text is in the quote's
/// own language. What the readers who checked it sign is kept apart, outside the app.
///
/// Only what a credited line cannot do without is required. Anything else may be missing, and
/// fields or kinds this version does not know are no reason to lose the quote. A field that is
/// there but broken is: without a damaged `speaker`, a character's words would pass for the
/// writer's own.
struct DailyQuote: Decodable, Equatable, Identifiable {
    let id: String
    let language: DailyQuoteLanguage
    let slot: Int
    let words: String
    let person: Person
    /// Who says it, when a character does.
    let speaker: String?
    let work: String
    let kind: Kind?
    /// The event of a speech, or the outlet of an interview.
    let venue: String?
    /// The chapter, act or poem, or who asked in an interview.
    let place: String?
    let date: SourceDate?
    let edition: Edition?
    /// A line for when the words around the quote narrow what it means.
    let meaning: String?
    /// What to look up, only when the quote comes from a real book.
    let book: BookReference?

    var pick: DailyQuotePick { DailyQuotePick(language: language, slot: slot) }

    struct Person: Decodable, Equatable {
        let name: String
        /// As shown, such as "1901–1980". A living person has none.
        let years: String?
    }

    /// The kind of source. One this version does not know keeps its name.
    struct Kind: RawRepresentable, Decodable, Hashable {
        let rawValue: String
        static let book = Self(rawValue: "book")
        static let essay = Self(rawValue: "essay")
        static let poem = Self(rawValue: "poem")
        static let play = Self(rawValue: "play")
        static let speech = Self(rawValue: "speech")
        static let interview = Self(rawValue: "interview")
        static let letter = Self(rawValue: "letter")
        static let article = Self(rawValue: "article")
    }

    /// A date and what happened then.
    struct SourceDate: Decodable, Equatable {
        let means: Meaning
        /// Negative before Christ.
        let year: Int
        let month: Int?
        let day: Int?
        /// True when the date is only roughly known.
        let about: Bool?

        struct Meaning: RawRepresentable, Decodable, Hashable {
            let rawValue: String
            static let firstPublished = Self(rawValue: "firstPublished")
            /// Published, but not for the first time, or not known to be.
            static let published = Self(rawValue: "published")
            static let firstPerformed = Self(rawValue: "firstPerformed")
            static let written = Self(rawValue: "written")
            static let spoken = Self(rawValue: "spoken")
            /// The day an interview took place.
            static let interviewed = Self(rawValue: "interviewed")
            /// The day an interview or a recording first went out.
            static let broadcast = Self(rawValue: "broadcast")
        }
    }

    /// The edition, text or recording the words were checked in, and where to find them there.
    struct Edition: Decodable, Equatable {
        let title: String
        let link: URL?
        let page: String?
        /// Minutes and seconds into a recording, such as "1:05".
        let time: String?
    }

    struct BookReference: Decodable, Equatable {
        let title: String
        let author: String
        /// Off unless the record turns it on: quoting a line says nothing about passing on its book.
        let findInDiscover: Bool
    }
}

// MARK: Reading a record

extension DailyQuote {
    private enum Keys: String, CodingKey {
        case id, language, slot, words, person, speaker, work, kind, venue, place, date, edition, meaning, book
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = try container.text(.id)
        language = try container.decode(DailyQuoteLanguage.self, forKey: .language)
        slot = try container.decode(Int.self, forKey: .slot)
        words = try container.text(.words)
        person = try container.decode(Person.self, forKey: .person)
        speaker = try container.optionalText(.speaker)
        work = try container.text(.work)
        kind = try container.optionalText(.kind).map(Kind.init)
        venue = try container.optionalText(.venue)
        place = try container.optionalText(.place)
        date = try container.decodeIfPresent(SourceDate.self, forKey: .date)
        edition = try container.decodeIfPresent(Edition.self, forKey: .edition)
        meaning = try container.optionalText(.meaning)
        book = try container.decodeIfPresent(BookReference.self, forKey: .book)
        guard (1...DailyQuotePick.slotsPerLanguage).contains(slot) else {
            throw DecodingError.dataCorruptedError(forKey: .slot, in: container, debugDescription: "No such slot")
        }
    }
}

extension DailyQuote.Person {
    private enum Keys: String, CodingKey { case name, years }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        name = try container.text(.name)
        years = try container.optionalText(.years)
    }
}

extension DailyQuote.SourceDate {
    private enum Keys: String, CodingKey { case means, year, month, day, about }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        means = Meaning(rawValue: try container.text(.means))
        year = try container.decode(Int.self, forKey: .year)
        month = try container.decodeIfPresent(Int.self, forKey: .month)
        day = try container.decodeIfPresent(Int.self, forKey: .day)
        about = try container.decodeIfPresent(Bool.self, forKey: .about)
        guard year != 0, (1...12).contains(month ?? 1), (1...31).contains(day ?? 1), day == nil || month != nil else {
            throw DecodingError.dataCorruptedError(forKey: .year, in: container, debugDescription: "Not a date")
        }
    }
}

extension DailyQuote.Edition {
    private enum Keys: String, CodingKey { case title, link, page, time }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        title = try container.text(.title)
        link = try container.decodeIfPresent(URL.self, forKey: .link)
        page = try container.optionalText(.page)
        time = try container.optionalText(.time)
        // The link is for the people who check the quote; Leaf shows no link. It has to be a web page.
        guard link.map({ ["http", "https"].contains($0.scheme?.lowercased()) && $0.host != nil }) ?? true else {
            throw DecodingError.dataCorruptedError(forKey: .link, in: container, debugDescription: "Not a web link")
        }
    }
}

extension DailyQuote.BookReference {
    private enum Keys: String, CodingKey { case title, author, findInDiscover }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        title = try container.text(.title)
        author = try container.text(.author)
        findInDiscover = try container.decodeIfPresent(Bool.self, forKey: .findInDiscover) ?? false
    }
}

private extension KeyedDecodingContainer {
    /// Text that says something; blank text is as bad as none.
    func text(_ key: Key) throws -> String {
        let value = try decode(String.self, forKey: key)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Blank text")
        }
        return value
    }

    func optionalText(_ key: Key) throws -> String? {
        try decodeIfPresent(String.self, forKey: key) == nil ? nil : text(key)
    }
}

// MARK: The collection

/// The quotes Leaf carries, by slot. Reading never fails: a record that cannot be read empties
/// its own slot, and a file that is missing or cannot be read empties them all. An empty slot
/// shows the Library's greeting.
struct DailyQuoteCollection {
    static let version = 1

    let quotes: [DailyQuotePick: DailyQuote]

    init(contentsOf file: URL?) {
        self.init(data: file.flatMap { try? Data(contentsOf: $0) })
    }

    init(data: Data?) {
        guard let data, let file = try? JSONDecoder().decode(File.self, from: data), file.version == Self.version else {
            quotes = [:]
            return
        }
        // Two quotes in one slot leave no telling which is meant, so that slot shows neither.
        quotes = Dictionary(grouping: file.quotes.compactMap(\.quote), by: \.pick).compactMapValues { $0.count == 1 ? $0[0] : nil }
    }

    subscript(pick: DailyQuotePick) -> DailyQuote? { quotes[pick] }

    private struct File: Decodable {
        let version: Int
        let quotes: [Record]
    }

    /// Takes the error, so that one bad record does not end the list.
    private struct Record: Decodable {
        let quote: DailyQuote?
        init(from decoder: Decoder) { quote = try? DailyQuote(from: decoder) }
    }
}
