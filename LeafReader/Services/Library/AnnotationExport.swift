import Foundation

/// A local review of one book's saved records. No book file is needed.
struct AnnotationExportReview {
    static let includesNotesByDefault = false

    struct Passage: Identifiable, Equatable {
        fileprivate var record: BookAnnotation
        fileprivate let position: Position?
        fileprivate let progress: Double?
        fileprivate let section: Section

        var id: UUID { record.id }
        var text: String { record.text }
        var locationLabel: String {
            if position != nil { return section.title }
            if let progress { return "\(section.title) (about \(Int((progress * 100).rounded()))% through the book)" }
            return section.title
        }

        fileprivate init(_ annotation: BookAnnotation, format: BookFormat) {
            record = annotation
            progress = (0...1).contains(annotation.fraction) ? annotation.fraction : nil
            record.fraction = progress ?? -1 // Normalize missing progress for snapshot equality.
            let chapter = AnnotationMarkdown.singleLine(annotation.chapter)
            let placed: Section
            if format == .pdf {
                let range = annotation.pdfRanges.filter(\.valid).min {
                    ($0.page, $0.location) < ($1.page, $1.location)
                }
                let cursor = PDFLocator.cursor(annotation.locator)
                let page = range?.page ?? cursor?.page
                if let range { position = .pdf(range.page, range.location) }
                else if let cursor, annotation.locator == PDFLocator.position(page: cursor.page, offset: cursor.offset) {
                    position = .pdf(cursor.page, cursor.offset)
                } else { position = nil }
                if let page, page < Int.max {
                    placed = Section(key: .page(page), title: "Page \(page + 1)")
                } else { placed = Section(key: .unknown, title: chapter.isEmpty ? "Passages" : chapter) }
            } else {
                let cfi = ExportCFI(annotation.locator)
                position = cfi.map(Position.epub)
                let legacySection = annotation.locator.hasPrefix("section:") ? Int(annotation.locator.dropFirst(8)) : nil
                let sectionNumber = cfi?.sectionNumber ?? legacySection.flatMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }
                placed = Section(key: cfi.map { .spine($0.spine) } ?? sectionNumber.map(Section.Key.legacy) ?? .unknown,
                                 title: chapter.isEmpty ? sectionNumber.map { "Section \($0)" } ?? "Passages" : chapter)
            }
            section = position == nil && progress == nil ? Section(key: .unplaced, title: "Unplaced passages") : placed
        }

        fileprivate func comesBefore(_ other: Passage) -> Bool {
            if record.createdAt != other.record.createdAt { return record.createdAt < other.record.createdAt }
            return id.uuidString < other.id.uuidString
        }
    }

    fileprivate struct Section: Equatable {
        enum Key: Equatable { case spine([Int]), legacy(Int), page(Int), unknown, unplaced }
        let key: Key
        let title: String
    }

    fileprivate enum Position: Comparable {
        case epub(ExportCFI)
        case pdf(Int, Int)

        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.epub(let a), .epub(let b)): return a < b
            case (.pdf(let page, let offset), .pdf(let otherPage, let otherOffset)):
                return (page, offset) < (otherPage, otherOffset)
            case (.epub, .pdf): return true
            case (.pdf, .epub): return false
            }
        }
    }

    let bookID: UUID
    private(set) var title: String
    private var author: String
    private(set) var passages: [Passage]
    private(set) var selected: Set<UUID>

    init(book: Book) {
        bookID = book.id
        title = AnnotationMarkdown.singleLine(book.title)
        author = Self.knownAuthor(book.author)
        passages = Self.passages(in: book)
        selected = Set(passages.map(\.id))
    }

    mutating func toggle(_ id: UUID) {
        if selected.remove(id) == nil, passages.contains(where: { $0.id == id }) { selected.insert(id) }
    }

    mutating func selectAll(_ enabled: Bool) {
        selected = enabled ? Set(passages.map(\.id)) : []
    }

    /// Reconcile synchronously against the store immediately before handing off a file.
    /// New records are available on review but never join the existing selection.
    mutating func refresh(from book: Book?) -> Bool {
        let previous = passages.filter { selected.contains($0.id) }
        guard let book, book.id == bookID else {
            passages = []
            selected = []
            return !previous.isEmpty
        }
        let latest = Self.passages(in: book)
        let latestSelection = latest.filter { selected.contains($0.id) }
        let latestTitle = AnnotationMarkdown.singleLine(book.title)
        let latestAuthor = Self.knownAuthor(book.author)
        let changed = latestTitle != title || latestAuthor != author ||
            Self.readingOrder(previous) != Self.readingOrder(latestSelection)
        title = latestTitle
        author = latestAuthor
        passages = latest
        selected = Set(latestSelection.map(\.id))
        return changed
    }

    func document(includesNotes: Bool) -> AnnotationExportDocument {
        var blocks = ["# " + AnnotationMarkdown.literal(title.isEmpty ? "Untitled book" : title)]
        if !author.isEmpty { blocks[0] += "\nBy " + AnnotationMarkdown.literal(author) }

        let ordered = Self.readingOrder(passages.filter { selected.contains($0.id) })
        var previous: Section?
        for passage in ordered {
            if passage.section != previous {
                blocks.append("## " + AnnotationMarkdown.literal(passage.section.title))
                previous = passage.section
            }
            if passage.position == nil, let progress = passage.progress {
                blocks.append("Approximate placement (\(Int((progress * 100).rounded()))% through the book)")
            }
            let quote = AnnotationMarkdown.lines(passage.text).map { line in
                line.isEmpty ? ">" : "> " + AnnotationMarkdown.literal(line)
            }.joined(separator: "\n")
            blocks.append(quote)
            if includesNotes, passage.record.hasTextNote {
                blocks.append("My note — " + AnnotationMarkdown.lines(passage.record.note).map(AnnotationMarkdown.literal).joined(separator: "\n"))
            }
        }
        return AnnotationExportDocument(filename: AnnotationMarkdown.filename(for: title), blocks: blocks,
                                        passageCount: ordered.count, includesNotes: includesNotes)
    }

    private static func knownAuthor(_ name: String) -> String {
        let author = AnnotationMarkdown.singleLine(name)
        return author.caseInsensitiveCompare("Unknown author") == .orderedSame ? "" : author
    }

    private static func passages(in book: Book) -> [Passage] {
        var seen = Set<UUID>()
        return readingOrder(book.annotations.compactMap { annotation in
            guard !annotation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(annotation.id).inserted else { return nil }
            return Passage(annotation, format: book.format)
        })
    }

    private static func readingOrder(_ passages: [Passage]) -> [Passage] {
        var exact: [(passage: Passage, position: Position)] = []
        var approximate: [(passage: Passage, progress: Double)] = []
        var unplaced: [Passage] = []
        for passage in passages {
            if let position = passage.position { exact.append((passage, position)) }
            else if let progress = passage.progress { approximate.append((passage, progress)) }
            else { unplaced.append(passage) }
        }
        exact.sort { $0.position == $1.position ? $0.passage.comesBefore($1.passage) : $0.position < $1.position }
        approximate.sort { $0.progress == $1.progress ? $0.passage.comesBefore($1.passage) : $0.progress < $1.progress }

        // Use saved progress only to place legacy passages among the exact positions.
        // Inconsistent saved fractions must never reorder exact positions.
        var result: [Passage] = []
        var remaining = approximate[...]
        for entry in exact {
            if let progress = entry.passage.progress {
                while let next = remaining.first, next.progress <= progress {
                    result.append(remaining.removeFirst().passage)
                }
            }
            result.append(entry.passage)
        }
        return result + remaining.map(\.passage) + unplaced.sorted { $0.comesBefore($1) }
    }
}

/// Reads the numeric steps and offsets emitted by Foliate in epubcfi.js.
/// Assertions are recovery hints. A range is ordered by its collapsed start.
private struct ExportCFI: Comparable {
    private struct Path: Comparable {
        let steps: [Int]
        let offset: Int

        init?(_ raw: Substring) {
            let pieces = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard (1...2).contains(pieces.count), pieces[0].first == "/" else { return nil }
            let parts = pieces[0].dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            steps = parts.compactMap(Self.number)
            guard !steps.isEmpty, steps.count == parts.count else { return nil }
            if pieces.count == 2 {
                guard let offset = Self.number(pieces[1]) else { return nil }
                self.offset = offset
            } else { offset = 0 }
        }

        private static func number(_ raw: Substring) -> Int? {
            guard raw.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(raw)
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.steps != rhs.steps { return lhs.steps.lexicographicallyPrecedes(rhs.steps) }
            return lhs.offset < rhs.offset
        }
    }

    private let paths: [Path]
    var spine: [Int] { paths[0].steps }
    let sectionNumber: Int

    init?(_ locator: String) {
        guard locator.hasPrefix("epubcfi("), locator.hasSuffix(")"),
              let numeric = Self.removingAssertions(locator.dropFirst(8).dropLast()) else { return nil }
        let parts = numeric.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 3 else { return nil }
        let start = parts.count == 1 ? String(parts[0]) : String(parts[0]) + parts[1]
        let groups = start.split(separator: "!", omittingEmptySubsequences: false)
        let paths = groups.compactMap(Path.init)
        guard paths.count == groups.count, paths.count >= 2, paths[0].steps.count >= 2,
              let item = paths[0].steps.last, item > 0, item.isMultiple(of: 2) else { return nil }
        self.paths = paths
        sectionNumber = item / 2
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.paths.lexicographicallyPrecedes(rhs.paths) }

    private static func removingAssertions(_ value: Substring) -> String? {
        var result = "", inside = false, escaped = false
        for character in value {
            if inside {
                if escaped { escaped = false }
                else if character == "^" { escaped = true }
                else if character == "]" { inside = false }
            } else if character == "[" { inside = true }
            else { result.append(character) }
        }
        return inside ? nil : result
    }
}

struct AnnotationExportDocument {
    let filename: String
    let blocks: [String]
    let passageCount: Int
    let includesNotes: Bool
    var markdown: String { blocks.joined(separator: "\n\n") + "\n" }
}

private enum AnnotationMarkdown {
    private static let escaped: Set<Character> = Set("\\`*_[]<>#&|~:@")
    private static let unsafeFilename = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
    private static let maxFilenameTitleBytes = 180

    static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    static func singleLine(_ text: String) -> String {
        lines(text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func literal(_ line: String) -> String {
        let leading = line.prefix { $0 == " " || $0 == "\t" }
        let content = line.dropFirst(leading.count)
        let number = content.prefix { $0.isASCII && $0.isNumber }
        var result = leading.map { $0 == " " ? "&#32;" : "&#9;" }.joined()
        for (index, character) in content.enumerated() {
            let blockMarker = index == 0 && "-+=".contains(character)
            let listMarker = !number.isEmpty && index == number.count && ".)".contains(character)
            if escaped.contains(character) || blockMarker || listMarker { result.append("\\") }
            result.append(character)
        }
        // Also break extended Markdown's bare www autolinks without changing rendered text.
        guard result.range(of: "www.", options: .caseInsensitive) != nil else { return result }
        return result.replacingOccurrences(of: #"(?i)\b(www)\."#, with: #"$1\\."#, options: .regularExpression)
    }

    static func filename(for title: String) -> String {
        let safe = title.map { character in
            character.unicodeScalars.contains(where: unsafeFilename.contains) ? "-" : String(character)
        }.joined()
        let filenamePadding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        var stem = "", bytes = 0
        for character in safe.trimmingCharacters(in: filenamePadding) {
            bytes += String(character).utf8.count
            if bytes > maxFilenameTitleBytes { break }
            stem.append(character)
        }
        stem = stem.trimmingCharacters(in: filenamePadding)
        return (stem.isEmpty ? "Book" : stem) + " - notes.md"
    }
}

/// Give each share its own directory so concurrent exports never replace each other.
final class AnnotationExportFile {
    let url: URL
    private let directory: URL

    init(document: AnnotationExportDocument, root: URL = FileManager.default.temporaryDirectory) throws {
        directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(document.filename, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try Data(document.markdown.utf8).write(to: url, options: .atomic) }
        catch {
            remove()
            throw error
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    deinit { remove() }
}
