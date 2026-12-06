import Foundation

/// Where the reader last stopped while reading in the ordinary way: turning pages or
/// scrolling, not jumping. A jump from Contents, Search, a saved place or the progress
/// bar leaves it alone until the reader comes back or keeps the new place, so a recap
/// can always end before text the reader has actually reached.
struct ReadingMarker: Codable, Equatable {
    /// The book file this stop belongs to; a marker of another edition is not used.
    var edition: String
    /// The reader's place then. Its start is the first text of that screen.
    var locator: String
    var progress: Double
    var chapter: String
    /// When the reader last turned a page or scrolled there.
    var readAt: Date
    /// The reader has jumped away and has neither returned nor kept the new place.
    var jumpPending = false

    private enum CodingKeys: String, CodingKey { case edition, locator, progress, chapter, readAt, jumpPending }
    init(edition: String, locator: String, progress: Double, chapter: String, readAt: Date, jumpPending: Bool = false) {
        self.edition = edition; self.locator = String(locator.prefix(2000))
        self.progress = progress.isFinite ? min(1, max(0, progress)) : 0
        self.chapter = String(chapter.prefix(300)); self.readAt = readAt; self.jumpPending = jumpPending
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(edition: try values.decode(String.self, forKey: .edition), locator: try values.decode(String.self, forKey: .locator),
                  progress: (try? values.decode(Double.self, forKey: .progress)) ?? 0,
                  chapter: (try? values.decode(String.self, forKey: .chapter)) ?? "",
                  readAt: try values.decode(Date.self, forKey: .readAt),
                  jumpPending: (try? values.decode(Bool.self, forKey: .jumpPending)) ?? false)
    }

    /// "Chapter 3 · 41%", or the percentage alone for a section without a title.
    var label: String {
        let percent = "\(Int((progress * 100).rounded(.down)))%"
        let name = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? percent : "\(name) · \(percent)"
    }
}

/// The sizes and thresholds of Recap, each in one place.
enum RecapPolicy {
    /// How long after the last reading stop Leaf offers a recap by itself.
    static let offerAfter: TimeInterval = 72 * 60 * 60
    /// The most book text one recap sends, counted in characters. The alternative the
    /// product notes ask to be compared is `largerWindowCharacters`.
    static let windowCharacters = 6_000
    static let largerWindowCharacters = 12_000
    /// Less readable text than this before the stop is not worth a request.
    static let minimumCharacters = 240
    /// A source block: a paragraph or a few short ones, small enough to be saved whole.
    static let blockCharacters = 600
    static let points = 3
    static let pointCharacters = 400
    /// The reader counts as back at the recap's place within this much text before it:
    /// after a reflow the same page can begin up to a screen earlier.
    static let samePlaceSlack = 4_000
    /// The same allowance where only the book's progress is known.
    static let samePlaceProgress = 0.01
    /// Formats whose saved place resolves to an exact text position. A text PDF waits
    /// for its own boundary tests.
    static let formats: Set<BookFormat> = [.epub, .mobi, .azw, .azw3, .prc]

    /// The time used to judge the gap; UI tests move it forward instead of waiting three days.
    static var now: Date {
        #if DEBUG
        if let ahead = UITesting.value(.recapClock).flatMap(TimeInterval.init) { return Date().addingTimeInterval(ahead) }
        #endif
        return Date()
    }
    /// The stop a recap may end at, if this book has a reliable one.
    static func stop(for book: Book) -> ReadingMarker? {
        guard formats.contains(book.format), let marker = book.readingMarker,
              marker.edition == book.fingerprint, marker.locator.contains("epubcfi(") else { return nil }
        return marker
    }
    /// Whether opening the book may offer a recap: it has a reading stop with no jump
    /// left open, from long enough ago. The reader then checks that the book really
    /// reopened at that stop (`samePlace`) before offering.
    static func offers(_ marker: ReadingMarker?, book: Book, now: Date = RecapPolicy.now) -> Bool {
        guard let marker, stop(for: book) == marker, !marker.jumpPending else { return false }
        return now.timeIntervalSince(marker.readAt) >= offerAfter
    }
    /// Two page starts that are the same reading place: a reflow moves the start of a page
    /// by less than a screen of text.
    static func samePlace(_ first: BookTextBoundary, _ second: BookTextBoundary) -> Bool {
        first.section == second.section && abs(first.offset - second.offset) <= samePlaceSlack
    }
}

/// A finished recap, saved in its reply. The text it rests on is in the reply's
/// passages; each point names one of them.
struct ChatRecap: Codable, Equatable {
    struct Point: Codable, Equatable {
        var text: String
        /// Which of the reply's saved passages supports this point.
        var source: Int
    }
    /// Where the recap ends: the start of the screen the reader had stopped on.
    var cutoff: ChatPassages.Cutoff
    /// The chapter or section of that place, for the coverage label.
    var chapter: String
    var points: [Point]

    private enum CodingKeys: String, CodingKey { case cutoff, chapter, points }
    init(cutoff: ChatPassages.Cutoff, chapter: String, points: [Point]) {
        self.cutoff = cutoff; self.chapter = String(chapter.prefix(300))
        self.points = points.prefix(RecapPolicy.points).map { Point(text: String($0.text.prefix(RecapPolicy.pointCharacters)), source: $0.source) }
    }
    /// A recap that cannot be read leaves a reply with its text and no points; it never
    /// stops the conversation from opening.
    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        self.init(cutoff: (try? values?.decode(ChatPassages.Cutoff.self, forKey: .cutoff)) ?? .init(section: 0, offset: 0, progress: nil),
                  chapter: (try? values?.decode(String.self, forKey: .chapter)) ?? "",
                  points: (try? values?.decode([Point].self, forKey: .points)) ?? [])
    }

    /// "Chapter 3 · 41%": what the recap covers up to.
    var coverage: String {
        let name = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let progress = cutoff.progress, progress.isFinite else { return name.isEmpty ? "Section \(cutoff.section + 1)" : name }
        let percent = "\(Int((min(1, max(0, progress)) * 100).rounded(.down)))%"
        return name.isEmpty ? percent : "\(name) · \(percent)"
    }
    /// The points that still have their saved excerpt, with it. A point whose excerpt is
    /// missing is not shown: a recap never stands without the text it rests on.
    func supported(by passages: ChatPassages?) -> [(point: Point, source: ChatPassage)] {
        guard let excerpts = passages?.excerpts else { return [] }
        return points.compactMap { point in excerpts.indices.contains(point.source) ? (point, excerpts[point.source]) : nil }
    }
    /// Whether the reader is now at an earlier place than this recap ends at, so it
    /// could tell them something they have not read again yet.
    func isAhead(of place: BookTextBoundary?, progress: Double?) -> Bool {
        if let place {
            if place.section != cutoff.section { return place.section < cutoff.section }
            return place.offset + RecapPolicy.samePlaceSlack < cutoff.offset
        }
        guard let progress, let end = cutoff.progress else { return false }
        return progress + RecapPolicy.samePlaceProgress < end
    }
}
