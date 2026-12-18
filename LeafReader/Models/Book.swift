import Foundation

// Formats are deliberately explicit: unsupported or encrypted books are never silently converted.
enum BookFormat: String, Codable, CaseIterable, Identifiable {
    case epub, pdf, mobi, azw, azw3, prc, fb2, fbz, cbz, txt, md, html, rtf
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var isWebBook: Bool { self != .pdf }
    var hasLibraryArtwork: Bool { ![BookFormat.txt, .md, .html, .rtf].contains(self) }
    static func detect(_ url: URL) -> BookFormat? {
        if url.lastPathComponent.lowercased().hasSuffix(".fb2.zip") { return .fbz }
        switch url.pathExtension.lowercased() {
        case "htm": return .html
        case "markdown": return .md
        default: return BookFormat(rawValue: url.pathExtension.lowercased())
        }
    }
    static let summary = "EPUB, PDF, MOBI, AZW, AZW3, PRC, FB2, FBZ, CBZ, TXT, Markdown, HTML, and RTF"
}

struct BookBookmark: Identifiable, Codable, Equatable {
    var id = UUID()
    var label: String
    var locator: String
    var fraction: Double
    var createdAt = Date()
}

/// Reads the numeric steps and offsets emitted by Foliate in epubcfi.js.
/// Assertions are recovery hints. Compare the paths and text offsets within the same edition.
struct BookCFI: Comparable {
    enum Endpoint { case start, end }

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

    init?(_ locator: String, endpoint: Endpoint = .start) {
        guard locator.hasPrefix("epubcfi("), locator.hasSuffix(")"),
              let numeric = Self.removingAssertions(locator.dropFirst(8).dropLast()) else { return nil }
        let parts = numeric.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 3 else { return nil }
        let position = parts.count == 1 ? String(parts[0]) : String(parts[0]) + parts[endpoint == .start ? 1 : 2]
        let groups = position.split(separator: "!", omittingEmptySubsequences: false)
        let paths = groups.compactMap(Path.init)
        guard paths.count == groups.count, paths.count >= 2, paths[0].steps.count >= 2,
              let item = paths[0].steps.last, item > 0, item.isMultiple(of: 2) else { return nil }
        self.paths = paths
        sectionNumber = item / 2
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.paths.lexicographicallyPrecedes(rhs.paths) }

    static func displayedRange(_ locator: String) -> Range<Self>? {
        guard let first = Self(locator), let last = Self(locator, endpoint: .end),
              first.paths.dropLast() == last.paths.dropLast(), first < last else { return nil }
        // The last offset can also be the beginning of the next page.
        return first..<last
    }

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

/// What the reader thought of a book once finished: a few private words and one
/// favorite saved passage. It stays in their library and, with iCloud Drive sync on,
/// on their own devices; nothing is shared.
struct BookVerdict: Codable, Equatable {
    /// The longest verdict kept, in characters.
    static let textLimit = 2000
    var text: String
    /// One of the book's saved passages (an annotation); nil for none.
    var passageID: UUID?
    /// When it last changed, so iCloud sync keeps the newer edit, including a clearing.
    var updatedAt: Date
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && passageID == nil }
}

/// A book's place in a series the reader grouped by hand: which series, its name and the
/// volume's place in the reading order.
struct BookSeries: Codable, Equatable {
    /// The longest series name kept, in characters.
    static let nameLimit = 120
    var id: UUID
    var name: String
    /// The volume's place in the order, from 1. Gaps left by a removed book are skipped.
    var position: Int
}

/// A cover the reader chose for a book, from a lookup site or Photos, or a reset back to the
/// book's own art (or Leaf's placeholder). The book file and its own art are never changed;
/// the chosen picture is a separate image named after the book's fingerprint and a version.
struct BookCoverChoice: Codable, Equatable {
    /// The chosen image's file name, or nil for a reset to the book's own cover.
    var image: String?
    /// Where it came from, such as "Open Library" or "Photos".
    var source: String?
    /// When it was chosen or reset, so iCloud sync keeps the latest edit.
    var updatedAt: Date
}

struct Book: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var author: String
    var fileName: String
    var format: BookFormat
    var fingerprint: String
    var importedAt = Date()
    var lastOpenedAt: Date?
    var progress: Double = 0
    var locator: String = ""
    var coverFileName: String?
    var metadataVersion: Int?
    var catalogSource: String?
    var isFavorite = false
    var bookmarks: [BookBookmark] = []
    var annotations: [BookAnnotation] = []
    // When the reading position and favorite last changed, so iCloud sync can
    // keep the newer one. Older libraries have none.
    var positionUpdatedAt: Date?
    var favoriteUpdatedAt: Date?
    var verdict: BookVerdict?
    var series: BookSeries?
    /// When the series membership last changed, so iCloud sync keeps the newer one, a removal included.
    var seriesUpdatedAt: Date?
    /// The last place reached by ordinary reading, for Recap. Kept on this device.
    var readingMarker: ReadingMarker?
    /// The last time the place moved by reading: a page turn, a scroll or listening, never a jump.
    var lastReadAt: Date?
    /// Finished is a status of its own, set by reading to the end or by hand; progress never sets or clears it.
    var finishedAt: Date?
    /// When Finished was last set or cleared, so iCloud sync keeps the newer change.
    var finishedUpdatedAt: Date?
    /// Taken off Continue reading by hand at this time; reading the book again brings it back.
    var shelfRemovedAt: Date?
    /// When the shelf removal was last set or undone, so iCloud sync keeps the newer change.
    var shelfUpdatedAt: Date?
    /// A cover chosen by the reader, shown in place of the book's own art.
    var coverChoice: BookCoverChoice?
    var isFinished: Bool { finishedAt != nil }
    var progressLabel: String { ReadingStatus(self).label }
    var paletteIndex: Int { Int(fingerprint.prefix(4), radix: 16).map { $0 % 5 } ?? 0 }
}

extension Book {
    // New annotations must not make libraries saved by earlier versions unreadable.
    private enum CodingKeys: String, CodingKey {
        case id, title, author, fileName, format, fingerprint, importedAt, lastOpenedAt
        case progress, locator, coverFileName, metadataVersion, catalogSource, isFavorite, bookmarks, annotations
        case positionUpdatedAt, favoriteUpdatedAt, verdict, series, seriesUpdatedAt, readingMarker
        case lastReadAt, finishedAt, finishedUpdatedAt, shelfRemovedAt, shelfUpdatedAt, coverChoice
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        author = try values.decode(String.self, forKey: .author)
        fileName = try values.decode(String.self, forKey: .fileName)
        format = try values.decode(BookFormat.self, forKey: .format)
        fingerprint = try values.decode(String.self, forKey: .fingerprint)
        importedAt = try values.decode(Date.self, forKey: .importedAt)
        lastOpenedAt = try values.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        progress = try values.decode(Double.self, forKey: .progress)
        locator = try values.decode(String.self, forKey: .locator)
        coverFileName = try values.decodeIfPresent(String.self, forKey: .coverFileName)
        metadataVersion = try values.decodeIfPresent(Int.self, forKey: .metadataVersion)
        catalogSource = try values.decodeIfPresent(String.self, forKey: .catalogSource)
        isFavorite = try values.decode(Bool.self, forKey: .isFavorite)
        bookmarks = try values.decode([BookBookmark].self, forKey: .bookmarks)
        annotations = try values.decodeIfPresent([BookAnnotation].self, forKey: .annotations) ?? []
        positionUpdatedAt = try values.decodeIfPresent(Date.self, forKey: .positionUpdatedAt)
        favoriteUpdatedAt = try values.decodeIfPresent(Date.self, forKey: .favoriteUpdatedAt)
        verdict = try values.decodeIfPresent(BookVerdict.self, forKey: .verdict)
        series = try values.decodeIfPresent(BookSeries.self, forKey: .series)
        seriesUpdatedAt = try values.decodeIfPresent(Date.self, forKey: .seriesUpdatedAt)
        // A marker that cannot be read is no marker; the book itself still opens.
        readingMarker = (try? values.decodeIfPresent(ReadingMarker.self, forKey: .readingMarker)) ?? nil
        lastReadAt = try values.decodeIfPresent(Date.self, forKey: .lastReadAt)
        finishedAt = try values.decodeIfPresent(Date.self, forKey: .finishedAt)
        finishedUpdatedAt = try values.decodeIfPresent(Date.self, forKey: .finishedUpdatedAt)
        shelfRemovedAt = try values.decodeIfPresent(Date.self, forKey: .shelfRemovedAt)
        shelfUpdatedAt = try values.decodeIfPresent(Date.self, forKey: .shelfUpdatedAt)
        // A choice that cannot be read is no choice; the book keeps its own cover.
        coverChoice = (try? values.decodeIfPresent(BookCoverChoice.self, forKey: .coverChoice)) ?? nil
    }
}

struct Chapter: Identifiable, Equatable {
    var id: String { tocID ?? href }
    let label: String
    let href: String
    var depth: Int = 0
    // A volume and its first chapter can share an href; TOC identity stays unique.
    var tocID: String? = nil
}

struct BookSearchResult: Identifiable {
    let id = UUID()
    let label: String
    let excerpt: String
    let locator: String
}

struct LibraryNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

enum LibraryError: LocalizedError {
    case unsupported(String), tooLarge, empty, unavailable, invalidPDF, unsafePath, duplicate
    var errorDescription: String? {
        switch self {
        case .unsupported(let name) where name.lowercased().hasSuffix(".zip"):
            return "For ZIP archives, choose an FB2 book with a .fb2.zip filename."
        case .unsupported(let name): return "\(name) is not a supported book. Choose \(BookFormat.summary)."
        case .tooLarge: return "This book is larger than 100 MB. Import a smaller copy to keep reading responsive."
        case .empty: return "This file is empty. Download the book again and try importing it."
        case .unavailable: return "The book file could not be found. Remove this entry and import the book again."
        case .invalidPDF: return "This file could not be opened as a PDF. Check that the download is complete."
        case .unsafePath: return "The file path could not be opened."
        case .duplicate: return "This book is already in your library."
        }
    }
}
