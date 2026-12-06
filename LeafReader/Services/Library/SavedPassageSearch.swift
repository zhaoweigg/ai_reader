import Foundation

/// Search saved records in memory. Locators are carried through unchanged.
struct SavedPassageSearch {
    private static let contextCharacters = 36
    private static let comparison: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    struct Excerpt: Equatable {
        let before: String
        let match: String
        let after: String

        init(_ text: String, match range: Range<String.Index>? = nil, context: Int? = nil) {
            guard let range else {
                let end = context.map { text.index(text.startIndex, offsetBy: $0, limitedBy: text.endIndex) ?? text.endIndex } ?? text.endIndex
                before = String(text[..<end]) + (end != text.endIndex ? "…" : "")
                match = ""
                after = ""
                return
            }

            let start = context.flatMap { text.index(range.lowerBound, offsetBy: -$0, limitedBy: text.startIndex) } ?? text.startIndex
            let end = context.flatMap { text.index(range.upperBound, offsetBy: $0, limitedBy: text.endIndex) } ?? text.endIndex
            before = (start != text.startIndex ? "…" : "") + text[start..<range.lowerBound]
            match = String(text[range])
            after = String(text[range.upperBound..<end]) + (end != text.endIndex ? "…" : "")
        }
    }

    struct Hit: Identifiable {
        enum ID: Hashable { case annotation(UUID), bookmark(UUID) }
        enum Source: Hashable { case quote, note, title, bookmark }

        let id: ID
        let locator: String
        let location: String
        let excerpt: Excerpt
        let source: Source
        let createdAt: Date

        var isContentMatch: Bool { source == .quote || source == .note }
        fileprivate var recordID: UUID {
            switch id { case .annotation(let id), .bookmark(let id): return id }
        }
    }

    struct Group: Identifiable {
        let book: Book
        let title: Excerpt
        let hits: [Hit]
        var id: UUID { book.id }
        fileprivate var hasContentMatch: Bool { hits.first?.isContentMatch == true }
    }

    let phrase: String

    init?(_ query: String) {
        phrase = Self.oneLine(query)
        guard !phrase.isEmpty else { return nil }
    }

    func groups(in books: [Book]) -> [Group] {
        let groups: [Group] = books.compactMap { book in
            let title = Self.oneLine(book.title)
            let titleRange = match(in: title)
            var hits = book.annotations.compactMap { hit(for: $0, book: book, titleMatches: titleRange != nil) }
            if titleRange != nil {
                hits += book.bookmarks.map { bookmark in
                    Hit(id: .bookmark(bookmark.id), locator: bookmark.locator, location: "",
                        excerpt: Excerpt(Self.oneLine(bookmark.label)), source: .bookmark, createdAt: bookmark.createdAt)
                }
            }
            guard !hits.isEmpty else { return nil }
            hits.sort {
                if $0.isContentMatch != $1.isContentMatch { return $0.isContentMatch }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.recordID.uuidString < $1.recordID.uuidString
            }
            return Group(book: book, title: Excerpt(title, match: titleRange), hits: hits)
        }
        // A book title hit should not crowd out a match in a passage or note.
        return groups.sorted {
            if $0.hasContentMatch != $1.hasContentMatch { return $0.hasContentMatch }
            let order = $0.book.title.localizedStandardCompare($1.book.title)
            if order != .orderedSame { return order == .orderedAscending }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private func hit(for annotation: BookAnnotation, book: Book, titleMatches: Bool) -> Hit? {
        let quote = Self.oneLine(annotation.text)
        let excerpt: Excerpt
        let source: Hit.Source
        if let range = match(in: quote) {
            excerpt = Excerpt(quote, match: range, context: Self.contextCharacters)
            source = .quote
        } else {
            let note = Self.oneLine(annotation.note)
            if let range = match(in: note) {
                excerpt = Excerpt(note, match: range, context: Self.contextCharacters)
                source = .note
            } else if titleMatches {
                excerpt = Excerpt(quote, context: Self.contextCharacters * 2)
                source = .title
            } else { return nil }
        }

        let chapter = Self.oneLine(annotation.chapter)
        let location: String
        if book.format == .pdf, let page = PDFLocator.pageIndex(annotation.locator), page < Int.max {
            location = "Page \(page + 1)"
        } else if !chapter.isEmpty { location = chapter }
        else if (0...1).contains(annotation.fraction) { location = "\(Int(annotation.fraction * 100))% through the book" }
        else { location = "" }
        return Hit(id: .annotation(annotation.id), locator: annotation.locator, location: location,
                   excerpt: excerpt, source: source, createdAt: annotation.createdAt)
    }

    private func match(in text: String) -> Range<String.Index>? {
        text.range(of: phrase, options: Self.comparison, locale: .current)
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
