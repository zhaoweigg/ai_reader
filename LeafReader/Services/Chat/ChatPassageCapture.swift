import Foundation

/// Turns book tool results, exactly as the provider received them, into the passages saved
/// with a reply. Only text inside a delivered result counts: what a tool found but the
/// result limit cut off was never sent, and is never saved.
enum ChatPassageCapture {
    /// One passage in a delivered tool result.
    struct Candidate: Equatable {
        var kind: ChatPassage.Kind
        var section: Int
        var chapter: String
        /// UTF-16 offset of the text's first character in the section's plain text.
        var start: Int
        var text: String
        /// The result ended inside this text.
        var cut: Bool
    }

    /// The passages in one result of the open book's search or passage-read tool.
    /// `output` is the result after the result limit, as it went into the request.
    /// `starts` says where each search result's text begins in its section, in the order
    /// of the results: a search result names the position of its match, not of its text.
    static func candidates(tool: String, output: String, starts: [Int] = []) -> [Candidate] {
        let object = ((try? JSONSerialization.jsonObject(with: Data(output.utf8))) ?? CutJSON.read(output)) as? [String: Any] ?? [:]
        switch tool {
        case "read_passage":
            guard let start = object["position"] as? Int, let passage = candidate(.read, object, start: start) else { return [] }
            return [passage]
        case "search_book":
            let results = object["results"] as? [Any] ?? []
            return results.enumerated().compactMap { index, result in
                guard index < starts.count, let result = result as? [String: Any] else { return nil }
                return candidate(.search, result, start: starts[index])
            }
        default: return []
        }
    }
    private static func candidate(_ kind: ChatPassage.Kind, _ object: [String: Any], start: Int) -> Candidate? {
        guard let section = object["section"] as? Int, section >= 0, start >= 0 else { return nil }
        let text: String, cut: Bool
        if let whole = object["text"] as? String { text = whole; cut = false }
        else if let partial = object["text"] as? CutJSON.Partial { text = partial.text; cut = true }
        else { return nil }
        // An empty result gave the provider nothing to answer from.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Candidate(kind: kind, section: section, chapter: object["chapter"] as? String ?? "", start: start, text: text, cut: cut)
    }

    /// What is saved with the reply: the distinct passages, most direct kind first and
    /// otherwise in the order they were sent, up to the saved limits. Nil when no book
    /// text was sent.
    static func passages(_ candidates: [Candidate], edition: String, cutoff: ChatPassages.Cutoff?) -> ChatPassages? {
        var distinct: [Candidate] = []
        for candidate in candidates {
            // The same place sent again is one passage: the longer text and the more
            // direct kind. The same words at another place are another passage.
            if let index = distinct.firstIndex(where: { $0.section == candidate.section && $0.start == candidate.start }) {
                let kept = distinct[index]
                var merged = candidate.text.utf16.count > kept.text.utf16.count ? candidate : kept
                merged.kind = candidate.kind.rank < kept.kind.rank ? candidate.kind : kept.kind
                distinct[index] = merged
            } else { distinct.append(candidate) }
        }
        guard !distinct.isEmpty else { return nil }
        let ordered = distinct.enumerated().sorted { ($0.element.kind.rank, $0.offset) < ($1.element.kind.rank, $1.offset) }.map(\.element)
        let saved = ordered.prefix(ChatPassages.savedLimit).map { candidate in
            ChatPassage(kind: candidate.kind, section: candidate.section, chapter: String(candidate.chapter.prefix(200)), start: candidate.start,
                        length: candidate.text.utf16.count, text: String(candidate.text.prefix(ChatPassages.savedCharacters)), cut: candidate.cut)
        }
        return ChatPassages(edition: edition, cutoff: cutoff, excerpts: saved, total: distinct.count)
    }
}

/// Reads JSON that may stop anywhere, as a tool result does at the result limit. Whatever
/// was complete before the end comes back as `JSONSerialization` would return it. A string
/// the end fell inside comes back as `Partial`, holding the characters before the end; a
/// number or a name the end fell inside is left out.
struct CutJSON {
    struct Partial: Equatable { let text: String }

    static func read(_ text: String) -> Any? {
        var reader = CutJSON(scalars: Array(text.unicodeScalars))
        return reader.value()
    }

    private let scalars: [Unicode.Scalar]
    private var index = 0
    /// The text ran out, or stopped being JSON: nothing after this point is read.
    private var ended = false

    private init(scalars: [Unicode.Scalar]) { self.scalars = scalars }

    private mutating func skipSpace() {
        while index < scalars.count, " \n\r\t".unicodeScalars.contains(scalars[index]) { index += 1 }
    }
    private mutating func value() -> Any? {
        skipSpace()
        guard index < scalars.count else { ended = true; return nil }
        switch scalars[index] {
        case "{": return object()
        case "[": return array()
        case "\"": return string()
        default: return literal()
        }
    }
    private mutating func object() -> [String: Any] {
        index += 1
        var members: [String: Any] = [:]
        while !ended {
            skipSpace()
            guard index < scalars.count else { ended = true; break }
            if scalars[index] == "}" { index += 1; break }
            if scalars[index] == "," { index += 1; continue }
            guard scalars[index] == "\"", let name = string() as? String else { ended = true; break }
            skipSpace()
            guard index < scalars.count, scalars[index] == ":" else { ended = true; break }
            index += 1
            if let member = value() { members[name] = member }
        }
        return members
    }
    private mutating func array() -> [Any] {
        index += 1
        var items: [Any] = []
        while !ended {
            skipSpace()
            guard index < scalars.count else { ended = true; break }
            if scalars[index] == "]" { index += 1; break }
            if scalars[index] == "," { index += 1; continue }
            if let item = value() { items.append(item) }
        }
        return items
    }
    private mutating func string() -> Any {
        index += 1
        var units: [UInt16] = []
        let escapes: [Unicode.Scalar: UInt16] = ["\"": 0x22, "\\": 0x5C, "/": 0x2F, "b": 0x08, "f": 0x0C, "n": 0x0A, "r": 0x0D, "t": 0x09]
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\"" { index += 1; return String(decoding: units, as: UTF16.self) }
            guard scalar == "\\" else {
                UTF16.encode(scalar) { units.append($0) }
                index += 1; continue
            }
            // An escape the end fell inside stands for a character that was not sent whole.
            guard index + 1 < scalars.count else { break }
            if scalars[index + 1] == "u" {
                guard index + 5 < scalars.count,
                      let unit = UInt16(String(String.UnicodeScalarView(scalars[(index + 2)...(index + 5)])), radix: 16) else { break }
                units.append(unit); index += 6
            } else {
                guard let unit = escapes[scalars[index + 1]] else { break }
                units.append(unit); index += 2
            }
        }
        ended = true
        // Half of a character written as two escapes is not a character.
        if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
        return Partial(text: String(decoding: units, as: UTF16.self))
    }
    private mutating func literal() -> Any? {
        let start = index
        while index < scalars.count, !",}] \n\r\t".unicodeScalars.contains(scalars[index]) { index += 1 }
        // A number the end fell inside is not the number that was sent.
        guard index < scalars.count, index > start else { ended = true; return nil }
        let token = String(String.UnicodeScalarView(scalars[start..<index]))
        switch token {
        case "true": return true
        case "false": return false
        case "null": return NSNull()
        default:
            if let whole = Int(token) { return whole }
            if let number = Double(token) { return number }
            ended = true; return nil
        }
    }
}
