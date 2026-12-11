import Foundation

/// Series the reader groups by hand: the volumes in their order, the one after a volume,
/// and titles that look like other volumes of the same series, to make grouping quick.
extension LibraryStore {
    /// The volumes of a series in reading order. A removed book simply drops out, and two
    /// books that share a place (edited on two devices) keep a stable order by title.
    func volumes(inSeries id: UUID) -> [Book] {
        books.filter { $0.series?.id == id }.sorted(by: Self.seriesOrder)
    }

    nonisolated static func seriesOrder(_ lhs: Book, _ rhs: Book) -> Bool {
        let left = lhs.series?.position ?? .max, right = rhs.series?.position ?? .max
        if left != right { return left < right }
        let title = lhs.title.localizedStandardCompare(rhs.title)
        return title == .orderedSame ? lhs.fingerprint < rhs.fingerprint : title == .orderedAscending
    }

    /// The book's place among the owned volumes of its series, from 1.
    func volumeNumber(_ id: UUID) -> Int? {
        guard let series = book(id)?.series else { return nil }
        return volumes(inSeries: series.id).firstIndex { $0.id == id }.map { $0 + 1 }
    }

    /// The owned volume that comes after this one in its series, if any.
    func nextVolume(after id: UUID) -> Book? {
        guard let series = book(id)?.series else { return nil }
        let volumes = volumes(inSeries: series.id)
        guard let index = volumes.firstIndex(where: { $0.id == id }), index + 1 < volumes.count else { return nil }
        return volumes[index + 1]
    }

    /// Makes `members` the series, in that order. Books that were in it and are not in
    /// `members` leave it; a member that was in another series moves to this one. An empty
    /// list ends the series. Each change is stamped so iCloud sync keeps the newer one.
    func setSeries(_ id: UUID, name: String, members: [UUID]) {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(BookSeries.nameLimit))
        var seen = Set<UUID>()
        let members = members.filter { book($0) != nil && seen.insert($0).inserted }
        let now = Date()
        for book in books where book.series?.id == id && !members.contains(book.id) {
            update(book.id) { $0.series = nil; $0.seriesUpdatedAt = now }
        }
        for (index, member) in members.enumerated() {
            let membership = BookSeries(id: id, name: name, position: index + 1)
            guard let book = book(member), book.series != membership else { continue }
            update(member) { $0.series = membership; $0.seriesUpdatedAt = now }
        }
        flush()
    }

    /// Other books whose titles read as volumes of the same series as `book`, in volume order.
    func seriesSuggestions(for book: Book, excluding: Set<UUID>) -> [Book] {
        let stem = SeriesTitle.stem(book.title)
        guard !stem.isEmpty else { return [] }
        return books.filter { $0.id != book.id && !excluding.contains($0.id) && SeriesTitle.stem($0.title) == stem }
            .sorted { SeriesTitle.order($0.title, $1.title) }
    }
}

/// Reads a volume number off a title: "Foundation 2", "Dune, Book 3", "The Expanse Vol. 4",
/// "Part II", "三体（第2部）", "盗墓笔记 第三卷". The rest of the title is the series stem.
enum SeriesTitle {
    private static let chineseDigits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
    // A marker word followed by a number (Arabic or Roman), or a bare Arabic number, at the end.
    private static let latin = try! NSRegularExpression(pattern:
        #"[\s,:;.\-–—(\[#]*(?:(?<![\p{L}\p{N}])(?:book|vol(?:ume)?|part|no|tome|band|livre)\.?\s*(\d{1,3}|[ivxlc]{1,7})|#?\s*(?<![\p{L}\p{N}])(\d{1,3}))\s*[)\]]?\s*$"#,
        options: [.caseInsensitive])
    private static let chinese = try! NSRegularExpression(pattern:
        #"[\s（(：:]*第?\s*([0-9]{1,3}|[零一二两三四五六七八九十百]{1,4})\s*[卷部册集辑][）)]?\s*$"#)

    /// The title without its volume marker, as written: a name for a new series.
    static func displayStem(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        for regex in [chinese, latin] {
            if let match = regex.firstMatch(in: trimmed, range: range), match.range.location > 0, let whole = Range(match.range, in: trimmed) {
                return String(trimmed[..<whole.lowerBound]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            }
        }
        return trimmed
    }

    /// The title without its volume marker, lowercased and without accents, for comparing.
    static func stem(_ title: String) -> String {
        displayStem(title).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The volume number a title carries, if it carries one.
    static func volume(_ title: String) -> Int? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if let match = chinese.firstMatch(in: trimmed, range: range), match.range.location > 0,
           let number = Range(match.range(at: 1), in: trimmed) {
            return Int(trimmed[number]) ?? chineseNumber(String(trimmed[number]))
        }
        if let match = latin.firstMatch(in: trimmed, range: range), match.range.location > 0 {
            for group in [1, 2] {
                guard let number = Range(match.range(at: group), in: trimmed) else { continue }
                let text = String(trimmed[number])
                return Int(text) ?? roman(text)
            }
        }
        return nil
    }

    /// Volume order: numbered titles by number, then the rest by title.
    static func order(_ lhs: String, _ rhs: String) -> Bool {
        switch (volume(lhs), volume(rhs)) {
        case let (left?, right?) where left != right: return left < right
        case (.some, nil): return true
        case (nil, .some): return false
        default: return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    private static func roman(_ text: String) -> Int? {
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
        let digits = text.lowercased().compactMap { values[$0] }
        guard digits.count == text.count, !digits.isEmpty else { return nil }
        var total = 0
        for (index, value) in digits.enumerated() {
            total += index + 1 < digits.count && value < digits[index + 1] ? -value : value
        }
        return total > 0 ? total : nil
    }

    private static func chineseNumber(_ text: String) -> Int? {
        var total = 0, current = 0
        for character in text {
            if let digit = chineseDigits[character] { current = digit }
            else if character == "十" { total += max(current, 1) * 10; current = 0 }
            else if character == "百" { total += max(current, 1) * 100; current = 0 }
            else { return nil }
        }
        total += current
        return total > 0 ? total : nil
    }
}
