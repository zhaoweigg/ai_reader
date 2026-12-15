import Foundation

/// Where a minutes portion stops, in text the reader gave: the amount of text a pace
/// covers in the minutes, then a natural break inside it, never past it.
struct Placement: Equatable {
    enum Kind { case chapter, paragraph, sentence, word }
    var offset: Int               // into the text given
    var kind: Kind
    var aboutMinutes: Int         // at least 1
    var latinWords: Int
    var cjkCharacters: Int
    var toEnd: Bool               // the book ends inside the amount
}

/// Places the stop of a minutes portion. Pure: the text and its block and chapter ends
/// come in as plain values, offsets are UTF-16 units into the text.
///
/// The break is chosen inside the amount, in this order: a chapter end in its last fifth;
/// else the last paragraph end in its last tenth; else the last sentence end; else the
/// last word or character. Reading may stop at a sentence or a word; Listen pauses only
/// after a whole sentence.
enum PortionPlacer {
    /// Reading. Counts Latin words and CJK characters by the text itself, each at its own pace.
    static func place(text: String, paragraphEnds: [Int], chapterEnds: [Int], reachesEnd: Bool,
                      minutes: Int, latinPerMinute: Double, cjkPerMinute: Double) -> Placement {
        let scan = Scan(text)
        let latinCost = 1 / max(1, latinPerMinute), cjkCost = 1 / max(1, cjkPerMinute)
        let budget = Double(max(1, minutes))
        // A token costs when it ends: a word after its last letter, a character on its own.
        let cost = scan.costs { token in token.isCJK ? cjkCost : latinCost }
        let choice = choose(scan: scan, cost: cost, budget: budget, paragraphEnds: paragraphEnds, chapterEnds: chapterEnds,
                            reachesEnd: reachesEnd, allowsWords: true)
        return scan.placement(choice.offset, kind: choice.kind, minutes: cost.at(choice.offset), toEnd: choice.toEnd)
    }

    /// Listening. Paces are UTF-16 units a second, already multiplied by the playback speed (`ReadAloudPace`).
    /// `fits` is nil when no whole sentence fits inside the time; `longer` is then the first whole sentence end.
    static func placeSpoken(text: String, paragraphEnds: [Int], chapterEnds: [Int], reachesEnd: Bool,
                            minutes: Int, latinUnitsPerSecond: Double, cjkUnitsPerSecond: Double)
        -> (fits: Placement?, longer: Placement?) {
        let scan = Scan(text)
        let latin = 1 / max(0.1, latinUnitsPerSecond) / 60, cjk = 1 / max(0.1, cjkUnitsPerSecond) / 60
        // Speech takes time for every unit it says: spaces and punctuation at the pace of the script around them.
        let cost = scan.unitCosts(latin: latin, cjk: cjk)
        let budget = Double(max(1, minutes))
        let choice = choose(scan: scan, cost: cost, budget: budget, paragraphEnds: paragraphEnds, chapterEnds: chapterEnds,
                            reachesEnd: reachesEnd, allowsWords: false)
        if choice.offset > 0 || choice.toEnd {
            return (scan.placement(choice.offset, kind: choice.kind, minutes: cost.at(choice.offset), toEnd: choice.toEnd), nil)
        }
        // No whole sentence fits: offer the first one that ends after the time.
        let breaks = scan.breaks(paragraphEnds: paragraphEnds, chapterEnds: chapterEnds)
        guard let first = breaks.first(where: { $0.offset > 0 && $0.kind != .word }) else {
            if reachesEnd { return (nil, scan.placement(scan.length, kind: .chapter, minutes: cost.at(scan.length), toEnd: true)) }
            return (nil, nil)
        }
        let toEnd = reachesEnd && first.offset >= scan.contentEnd
        return (nil, scan.placement(first.offset, kind: first.kind, minutes: cost.at(first.offset), toEnd: toEnd))
    }

    // MARK: Choosing

    private struct Choice { var offset: Int; var kind: Placement.Kind; var toEnd: Bool }

    private static func choose(scan: Scan, cost: Scan.Costs, budget: Double, paragraphEnds: [Int], chapterEnds: [Int],
                               reachesEnd: Bool, allowsWords: Bool) -> Choice {
        let tolerance = 1e-9
        // The whole of what is left fits: the book ends inside the amount.
        if reachesEnd, cost.at(scan.length) <= budget + tolerance {
            return Choice(offset: scan.length, kind: .chapter, toEnd: true)
        }
        let breaks = scan.breaks(paragraphEnds: paragraphEnds, chapterEnds: chapterEnds)
            .filter { $0.offset > 0 && cost.at($0.offset) <= budget + tolerance }
        func last(_ kinds: Set<Placement.Kind>, from share: Double) -> Scan.Break? {
            breaks.last { kinds.contains($0.kind) && cost.at($0.offset) >= budget * share - tolerance }
        }
        let found = last([.chapter], from: 0.8)
            ?? last([.chapter, .paragraph], from: 0.9)
            ?? last([.chapter, .paragraph, .sentence], from: 0)
            ?? (allowsWords ? last([.chapter, .paragraph, .sentence, .word], from: 0) : nil)
        guard let found else { return Choice(offset: 0, kind: .word, toEnd: false) }
        return Choice(offset: found.offset, kind: found.kind, toEnd: reachesEnd && found.offset >= scan.contentEnd)
    }
}

/// One pass over the text: its words and CJK characters, and every place a stop could go.
private struct Scan {
    struct Token { var start: Int; var end: Int; var isCJK: Bool }
    struct Break { var offset: Int; var kind: Placement.Kind }

    let text: String
    let units: [UInt16]
    let tokens: [Token]
    var length: Int { units.count }
    /// Where the last readable token ends: trailing white space and punctuation still count as the end.
    let contentEnd: Int

    init(_ text: String) {
        self.text = text
        units = Array(text.utf16)
        var tokens: [Token] = []
        var offset = 0
        var word: Int?          // start of the Latin word under way
        var wordEnd = 0
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            let width = scalar.utf16.count
            if Self.isCJK(scalar) {
                if let start = word { tokens.append(Token(start: start, end: wordEnd, isCJK: false)); word = nil }
                tokens.append(Token(start: offset, end: offset + width, isCJK: true))
            } else if Self.isWordPart(scalar) {
                if word == nil { word = offset }
                wordEnd = offset + width
            } else if word != nil, Self.joinsWord(scalar), index + 1 < scalars.count, Self.isWordPart(scalars[index + 1]),
                      !Self.isCJK(scalars[index + 1]) {
                // "don't", "well-known": one word.
                wordEnd = offset + width
            } else if word != nil, Self.isMark(scalar) {
                wordEnd = offset + width
            } else if let start = word {
                tokens.append(Token(start: start, end: wordEnd, isCJK: false)); word = nil
            }
            offset += width
        }
        if let start = word { tokens.append(Token(start: start, end: wordEnd, isCJK: false)) }
        self.tokens = tokens
        contentEnd = tokens.last?.end ?? 0
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F,   // Han
             0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF,                     // kana
             0x3005, 0x3007:                                                         // 々 〇
            return true
        default: return false
        }
    }
    static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }
    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value)
        }
    }
    static func joinsWord(_ scalar: Unicode.Scalar) -> Bool {
        [0x27, 0x2019, 0x2D, 0x2010, 0xB7].contains(scalar.value)
    }

    // MARK: Costs

    /// Minutes taken from the start of the text to each token's end.
    struct Costs {
        let ends: [Int]
        let totals: [Double]
        /// Minutes taken by everything ending at or before `offset`.
        func at(_ offset: Int) -> Double {
            var low = 0, high = ends.count
            while low < high {
                let mid = (low + high) / 2
                if ends[mid] <= offset { low = mid + 1 } else { high = mid }
            }
            return low == 0 ? 0 : totals[low - 1]
        }
    }

    func costs(_ cost: (Token) -> Double) -> Costs {
        var total = 0.0, totals: [Double] = []
        totals.reserveCapacity(tokens.count)
        for token in tokens { total += cost(token); totals.append(total) }
        return Costs(ends: tokens.map(\.end), totals: totals)
    }

    /// Spoken time: every UTF-16 unit, each at its script's pace. Units outside a token take the pace of the token before.
    func unitCosts(latin: Double, cjk: Double) -> Costs {
        var ends: [Int] = [], totals: [Double] = []
        var total = 0.0, cursor = 0, lastWasCJK = false
        for token in tokens {
            // The gap before this token, at the pace of the script around it.
            let gap = token.start - cursor
            if gap > 0 { total += Double(gap) * ((lastWasCJK || token.isCJK) ? cjk : latin) }
            total += Double(token.end - token.start) * (token.isCJK ? cjk : latin)
            ends.append(token.end); totals.append(total)
            cursor = token.end; lastWasCJK = token.isCJK
        }
        return Costs(ends: ends, totals: totals)
    }

    // MARK: Breaks

    /// Every place a stop could go, in order, each with the strongest kind that applies there.
    func breaks(paragraphEnds: [Int], chapterEnds: [Int]) -> [Break] {
        var kinds: [Int: Placement.Kind] = [:]
        func add(_ offset: Int, _ kind: Placement.Kind) {
            guard offset > 0, offset <= length, isBoundary(offset) else { return }
            if let current = kinds[offset], Self.rank(current) >= Self.rank(kind) { return }
            kinds[offset] = kind
        }
        for token in tokens { add(wordStop(after: token.end), .word) }
        for end in ReadAloudSentenceSplitter.sentenceEnds(in: text) { add(end, .sentence) }
        for end in paragraphEnds { add(end, .paragraph) }
        for end in chapterEnds { add(end, .chapter) }
        return kinds.map { Break(offset: $0.key, kind: $0.value) }.sorted { $0.offset < $1.offset }
    }

    private static func rank(_ kind: Placement.Kind) -> Int {
        switch kind { case .word: return 0; case .sentence: return 1; case .paragraph: return 2; case .chapter: return 3 }
    }

    /// After a word or a character, and after the punctuation glued to it (", " or "，"),
    /// but never into the next word.
    private func wordStop(after end: Int) -> Int {
        var offset = end
        while offset < length {
            let unit = units[offset]
            guard let scalar = Unicode.Scalar(unit), !scalar.properties.isWhitespace,
                  !Self.isWordPart(scalar), !Self.isCJK(scalar), !Self.opens(unit) else { break }
            offset += 1
        }
        return offset
    }

    private static func opens(_ unit: UInt16) -> Bool {
        [0x28, 0x5B, 0x7B, 0x201C, 0x2018, 0x300C, 0x300E, 0x300A, 0xFF08, 0x3010].contains(unit)
    }

    /// Never between the two halves of a surrogate pair.
    private func isBoundary(_ offset: Int) -> Bool {
        offset == length || !UTF16.isTrailSurrogate(units[offset])
    }

    func placement(_ offset: Int, kind: Placement.Kind, minutes: Double, toEnd: Bool) -> Placement {
        var latin = 0, cjk = 0
        for token in tokens where token.end <= offset { if token.isCJK { cjk += 1 } else { latin += 1 } }
        return Placement(offset: offset, kind: kind, aboutMinutes: max(1, Int(minutes.rounded())),
                         latinWords: latin, cjkCharacters: cjk, toEnd: toEnd)
    }
}
