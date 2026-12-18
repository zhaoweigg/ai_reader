import Foundation

struct FeatureGuideSearch {
    private let documents: [Document]

    /// The shipped guide’s index, made once.
    static let bundled = (try? FeatureGuideCatalog.bundled.get()).map(FeatureGuideSearch.init(catalog:))

    init(catalog: FeatureGuideCatalog) {
        self.init(entries: catalog.entries,
                  areaNames: Dictionary(uniqueKeysWithValues: catalog.orderedAreas.map { ($0.id, $0.name) }))
    }

    init(entries: [FeatureGuideEntry], areaNames: [String: String]) {
        documents = entries.enumerated().map { position, entry in
            let copy = entry.english
            let lines = copy.where + copy.default + copy.limits + (copy.sent ?? []) + copy.kept + copy.since
            let detail = (copy.moreDetail ?? []).flatMap { block -> [String] in
                switch block {
                case .paragraph(let text):
                    [text]
                case .stack(let heading, let lines):
                    [heading] + lines.flatMap { [$0.label, $0.value] }
                }
            }
            return Document(
                entry: entry,
                position: position,
                chineseWords: entry.searchWords["zh-Hans", default: []].map(Self.compact),
                tiers: [
                    [copy.title],
                    entry.controls,
                    entry.searchWords["en", default: []] + entry.searchWords["zh-Hans", default: []],
                    [areaNames[entry.area] ?? ""] + copy.summary + lines.flatMap { [$0.label, $0.value] } + detail
                ].map { $0.map(Self.compact) }
            )
        }
    }

    static func isEmpty(_ query: String) -> Bool {
        normalize(query).isEmpty
    }

    func results(for query: String) -> [FeatureGuideEntry] {
        let normalized = Self.normalize(query)
        let fullQuery = normalized.replacingOccurrences(of: " ", with: "")
        let terms = Self.termPattern.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
            .compactMap { Range($0.range, in: normalized) }
            .map { normalized[$0].replacingOccurrences(of: " ", with: "") }
        guard !terms.isEmpty else { return [] }

        let matches = documents.compactMap { document -> Match? in
            let ranks = terms.compactMap { term in
                document.tiers.firstIndex { fields in fields.contains { $0.contains(term) } }
            }.sorted(by: >)
            guard ranks.count == terms.count else { return nil }

            // Phrase quality breaks ties within the matched tiers. Use the strongest
            // tier that contains the phrase anywhere, so exact matches in lower tiers
            // cannot jump ahead of a prefix in the stronger tier.
            let phrase = document.tiers.enumerated().lazy.compactMap { tier, fields -> Int? in
                if fields.contains(fullQuery) { return tier * 3 }
                if fields.contains(where: { $0.hasPrefix(fullQuery) }) { return tier * 3 + 1 }
                if fields.contains(where: { $0.contains(fullQuery) }) { return tier * 3 + 2 }
                return nil
            }.first ?? Int.max
            return Match(document: document, ranks: ranks, phrase: phrase)
        }.sorted { lhs, rhs in
            if lhs.ranks != rhs.ranks { return lhs.ranks.lexicographicallyPrecedes(rhs.ranks) }
            if lhs.phrase != rhs.phrase { return lhs.phrase < rhs.phrase }
            return lhs.document.position < rhs.document.position
        }

        var seen = Set<String>()
        let found = matches.isEmpty ? entries(namedIn: fullQuery) : matches.map(\.document.entry)
        return found.filter { seen.insert($0.id).inserted }
    }

    /// A Chinese question such as 怎么换字体 is one run of characters that no field holds whole.
    /// Finds the entries whose Chinese search words it contains, the longest word first.
    private func entries(namedIn question: String) -> [FeatureGuideEntry] {
        guard Self.hasHan(question) else { return [] }
        var named: [(entry: FeatureGuideEntry, length: Int, position: Int)] = []
        for document in documents {
            let words = document.chineseWords.filter { question.contains($0) }
            guard let length = words.map(\.count).max() else { continue }
            named.append((document.entry, length, document.position))
        }
        return named.sorted { ($1.length, $0.position) < ($0.length, $1.position) }.map(\.entry)
    }

    private static let searchLocale = Locale(identifier: "en_US_POSIX")
    // Han words can be written continuously or with spaces; a change of script starts a new term.
    private static let termPattern = try! NSRegularExpression(pattern: #"\p{Han}+(?: \p{Han}+)*|[^\p{Han} ]+"#)

    private static func hasHan(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: \.properties.isIdeographic)
    }

    /// Traditional characters become Simplified, so 書籤 finds 书签.
    private static func simplified(_ text: String) -> String {
        guard hasHan(text) else { return text }
        return text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }

    private static func normalize(_ text: String) -> String {
        simplified(text.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive], locale: searchLocale)
            // The iPhone keyboard types a curly apostrophe; some control labels have a straight one.
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func compact(_ text: String) -> String {
        normalize(text).replacingOccurrences(of: " ", with: "")
    }

    private struct Document {
        let entry: FeatureGuideEntry
        let position: Int
        let chineseWords: [String]
        let tiers: [[String]]
    }

    private struct Match {
        let document: Document
        let ranks: [Int]
        let phrase: Int
    }
}
