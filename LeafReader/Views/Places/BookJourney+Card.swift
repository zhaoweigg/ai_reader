import Foundation

// Book journey: what a shared card may say (part 3 draws it). The summary holds no place,
// no date and no chapter title, so turning a mapped visit into one with no place leaves it
// exactly the same. City names are kept apart from it, offered only when part 3 asks.

extension BookJourney {
    /// The card's words and its chapter row.
    struct CardSummary: Equatable {
        /// A cell of the row, from modes only.
        enum Mark: Equatable { case read, listened, both, noRecord }
        struct Cell: Equatable {
            /// The timeline units it stands for: chapters, or a PDF's page indexes from 0.
            let units: ClosedRange<Int>
            let mark: Mark
        }
        /// What the two ends of the row are labelled.
        enum Ends: Equatable {
            /// "Ch. 1" … "Ch. 12": both end chapters carry an explicit number.
            case chapters(first: Int, last: Int)
            /// "p. 1" … "p. 80": a PDF.
            case pages(first: Int, last: Int)
            /// "Start" … "End": anything else, since a chapter title can hold a place, a
            /// private name or a spoiler.
            case startEnd
        }
        let title: String
        /// Nil when the book names no author.
        let author: String?
        /// Distinct visible local days, visits with no place included: "5 days with this book".
        let days: Int
        /// The row, from the book's first chapter (or page) to its last.
        let cells: [Cell]
        /// More units than `Rules.cardCellLimit`: the row shows even groups, labelled "By section".
        let isBySection: Bool
        let ends: Ends

        init(title: String, author: String?, places: BookPlaces, steps: [Step], cells timeline: [TimelineCell]) {
            self.title = title
            self.author = author
            days = Set(steps.map(\.day)).count
            let count: Int
            switch places.units {
            case .pages(let pages):
                count = max(1, pages, (steps.map(\.units.upperBound).max() ?? 0) + 1)
                ends = .pages(first: 1, last: count)
            case .chapters(let labels):
                count = max(1, timeline.count)
                let first = labels.first.flatMap(BookJourney.explicitChapterNumber)
                let last = labels.indices.contains(count - 1) ? BookJourney.explicitChapterNumber(labels[count - 1]) : nil
                if let first, let last { ends = .chapters(first: first, last: last) } else { ends = .startEnd }
            }
            var modes = Array(repeating: Set<BookPlaces.Mode>(), count: count)
            for step in steps {
                for unit in step.units where modes.indices.contains(unit) { modes[unit].insert(step.mode) }
            }
            let runs = count > BookJourney.Rules.cardCellLimit ? BookJourney.evenSplit(count, into: BookJourney.Rules.cardCellLimit)
                : Array(repeating: 1, count: count)
            var start = 0
            self.cells = runs.map { size in
                defer { start += size }
                let span = start...(start + size - 1)
                let here = span.reduce(into: Set<BookPlaces.Mode>()) { $0.formUnion(modes[$1]) }
                let mark: Mark = here.count == 2 ? .both : here.contains(.read) ? .read : here.contains(.listened) ? .listened : .noRecord
                return Cell(units: span, mark: mark)
            }
            isBySection = count > BookJourney.Rules.cardCellLimit
        }
    }

    /// The number a chapter's name gives itself, if it gives one explicitly: "Chapter 12",
    /// "CH. 12: The Kid", "12. The Kid", 第12章, 第十二章, 第三回. Nil for anything else
    /// ("Prologue", "Chapter Seven", 老槐树), so such a book's row reads Start and End.
    static func explicitChapterNumber(_ label: String) -> Int? {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let after = #"(?=$|[\s:.,;–—-])"#
        for pattern in [#"^(chapter|chap\.|ch\.)\s*[0-9]+"# + after, #"^[0-9]+"# + after] {
            if let match = name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return Int(String(name[match].filter { $0.isASCII && $0.isNumber }))
            }
        }
        if let match = name.range(of: #"^第\s*([0-9]+|[〇零一二两三四五六七八九十百千]+)\s*[章回节節卷部篇]"#, options: .regularExpression) {
            let number = name[match].dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            return Int(number) ?? chineseNumber(number)
        }
        return nil
    }

    /// 十二 → 12, 二十 → 20, 一百零五 → 105.
    static func chineseNumber(_ text: String) -> Int? {
        let digits: [Character: Int] = ["〇": 0, "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        guard !text.isEmpty else { return nil }
        var total = 0, current = 0
        for character in text {
            if let digit = digits[character] { current = digit }
            else if let unit = units[character] { total += (current == 0 ? 1 : current) * unit; current = 0 }
            else { return nil }
        }
        return total + current
    }

    // MARK: Cities

    /// A city a card may name, if the reader ticks it.
    struct CityCandidate: Identifiable, Equatable {
        /// The map's city key (`ReadingArea.cityKey`).
        let id: String
        /// As the offline place names call it, in the language the area was named in.
        let name: String
    }

    /// The cities a card may offer, from the offline labels of these areas only: their city
    /// names, each city once by the map's city key, sorted by name. Never a neighbourhood, a
    /// region, a country or a name the reader gave a place; never a hidden area; and never a
    /// name two cities in different regions share, since a friend could not tell which.
    static func cityCandidates(areas: [ReadingArea]) -> [CityCandidate] {
        var names: [String: String] = [:]
        for area in areas where !area.isHidden {
            guard let key = area.cityKey, let city = area.label?.city?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty else { continue }
            names[key] = city
        }
        let byName = Dictionary(grouping: names) { $0.value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
        return byName.values.filter { $0.count == 1 }.map { CityCandidate(id: $0[0].key, name: $0[0].value) }
            .sorted { first, second in
                let order = first.name.localizedStandardCompare(second.name)
                return order == .orderedSame ? first.id < second.id : order == .orderedAscending
            }
    }

    /// The cities ticked for one card: none at first, at most `Rules.cityChoiceLimit`.
    struct CityChoice: Equatable {
        private(set) var chosen: [String] = []
        /// Ticks or unticks a candidate. A third tick, or a city not offered, is refused.
        /// Returns whether anything changed.
        @discardableResult
        mutating func toggle(_ id: String, among candidates: [CityCandidate]) -> Bool {
            if let index = chosen.firstIndex(of: id) { chosen.remove(at: index); return true }
            guard candidates.contains(where: { $0.id == id }), chosen.count < Rules.cityChoiceLimit else { return false }
            chosen.append(id)
            return true
        }
        func canChoose(_ id: String) -> Bool { chosen.contains(id) || chosen.count < Rules.cityChoiceLimit }
        /// The ticked names, in the candidates' order, leaving out any no longer offered.
        func names(among candidates: [CityCandidate]) -> [String] {
            candidates.filter { chosen.contains($0.id) }.map(\.name)
        }
    }
}
