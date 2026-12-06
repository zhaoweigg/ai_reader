import XCTest
@testable import LeafReader

final class AnnotationExportTests: XCTestCase {
    private func book(_ annotations: [BookAnnotation], title: String = "The Long Walk", author: String = "Lin Chen",
                      format: BookFormat = .epub) -> Book {
        Book(id: UUID(), title: title, author: author, fileName: "offloaded.\(format.rawValue)",
             format: format, fingerprint: "export-fixture", annotations: annotations)
    }

    private func passage(_ text: String, _ locator: String, chapter: String = "Departure",
                         progress: Double = 0.25, note: String = "", created: TimeInterval = 10) -> BookAnnotation {
        BookAnnotation(text: text, locator: locator, chapter: chapter, fraction: progress, note: note,
                       createdAt: Date(timeIntervalSince1970: created))
    }

    func testEPUBUsesNumericalRangeStartsAndStableTiesAcrossRepeatedChapterNames() {
        let chapterTen = passage("Ten", "epubcfi(/6/20!/4,/2/1:0,/2/1:6)", progress: 0.2, created: 1)
        let later = passage("Later", "epubcfi(/6/4!/4/6/1:10)", progress: 0.1, created: 1)
        var earlier = passage("Earlier", "epubcfi(/6/4[one^]two]!/4/6,/1:2[foo,bar],/1:90)", progress: 0.3, created: 3)
        earlier.id = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        var tied = passage("Stable tie", "epubcfi(/6/4!/4/6,/1:2,/1:7)", created: 3)
        tied.id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let first = passage("Oldest tie", "epubcfi(/6/4!/4/6/1:2)", created: 2)
        let source = book([chapterTen, later, earlier, tied, first])
        let document = AnnotationExportReview(book: source).document(includesNotes: false)

        XCTAssertEqual(document.blocks, ["# The Long Walk\nBy Lin Chen", "## Departure", "> Oldest tie", "> Stable tie",
                                         "> Earlier", "> Later", "## Departure", "> Ten"])
    }

    func testPDFUsesFirstPageAndOffsetAndDoesNotDuplicateAPassageAcrossPages() {
        var multi = passage("Across the turn", "pdf:2", created: 0)
        multi.pdfRanges = [.init(page: 3, location: 0, length: 5), .init(page: 2, location: 40, length: 4)]
        var samePage = passage("Before the turn", "pdf:2", created: 5)
        samePage.pdfRanges = [.init(page: 2, location: 8, length: 9)]
        var next = passage("A different passage", "pdf:3")
        next.pdfRanges = [.init(page: 3, location: 6, length: 10)]
        let document = AnnotationExportReview(book: book([multi, next, samePage], format: .pdf)).document(includesNotes: false)

        XCTAssertEqual(document.blocks, ["# The Long Walk\nBy Lin Chen", "## Page 3", "> Before the turn", "> Across the turn",
                                         "## Page 4", "> A different passage"])
    }

    func testLegacyProgressAndMissingPositionsKeepFullTextAndLabelUncertainty() {
        let first = passage("Opening", "epubcfi(/6/2!/4/2)", chapter: "", progress: 0.1)
        let last = passage("Ending", "epubcfi(/6/8!/4/2)", chapter: "", progress: 0.9)
        let legacy = passage("Saved in the middle", "section:2", chapter: "", progress: 0.5)
        let unplaced = passage("Place unknown", "", chapter: "", progress: .nan)
        var review = AnnotationExportReview(book: book([last, unplaced, legacy, first], author: "Unknown author"))

        XCTAssertEqual(review.document(includesNotes: false).blocks,
                       ["# The Long Walk", "## Section 1", "> Opening", "## Section 3",
                        "Approximate placement (50% through the book)", "> Saved in the middle",
                        "## Section 4", "> Ending", "## Unplaced passages", "> Place unknown"])
        review.selectAll(false)
        XCTAssertEqual(review.document(includesNotes: true).passageCount, 0)
        XCTAssertEqual(review.document(includesNotes: true).blocks, ["# The Long Walk"])
    }

    func testExactMarkdownPreservesUnicodeParagraphsAndTreatsMarkupAsLiteral() throws {
        var saved = passage("第一行\r\n\r\n# **字**\n[文字](https://example.com) ![圖](https://example.com/a.png)\nwww.example.com",
                            "epubcfi(/6/2!/4/2)", chapter: "出發", note: "私人的筆記\n\n1. 一句話")
        saved.voiceNote = VoiceNote(id: UUID(), duration: 5, byteCount: 200, sha256: String(repeating: "a", count: 64))
        let review = AnnotationExportReview(book: book([saved], title: "長路 #1", author: "林晨"))
        let document = review.document(includesNotes: true)

        XCTAssertEqual(document.markdown, """
            # 長路 \\#1
            By 林晨

            ## 出發

            > 第一行
            >
            > \\# \\*\\*字\\*\\*
            > \\[文字\\](https\\://example.com) !\\[圖\\](https\\://example.com/a.png)
            > www\\.example.com

            My note — 私人的筆記

            1\\. 一句話

            """)
        XCTAssertFalse(review.document(includesNotes: false).markdown.contains("私人的筆記"))
        let rendered = try AttributedString(markdown: document.markdown, options: .init(interpretedSyntax: .full))
        XCTAssertTrue(rendered.runs.allSatisfy { $0.link == nil })
        XCTAssertTrue(rendered.characters.contains("字"))
    }

    func testRefreshFlagsSelectedEditsAndDeletionsWithoutSelectingArrivals() {
        let saved = passage("First", "epubcfi(/6/2!/4/2)", note: "Private")
        let other = passage("Excluded", "epubcfi(/6/2!/4/4)")
        var source = book([saved, other])
        var review = AnnotationExportReview(book: source)
        review.toggle(other.id)
        let preview = review.document(includesNotes: true)

        let arrival = passage("Arrived during review", "epubcfi(/6/4!/4/2)")
        source.annotations.append(arrival)
        XCTAssertFalse(review.refresh(from: source))
        XCTAssertEqual(review.passages.count, 3)
        XCTAssertEqual(review.selected, [saved.id])
        source.annotations[0].note = "Updated during review"
        XCTAssertTrue(review.refresh(from: source))
        XCTAssertTrue(preview.markdown.contains("Private"))
        XCTAssertTrue(review.document(includesNotes: true).markdown.contains("Updated during review"))
        XCTAssertFalse(review.refresh(from: source))

        source.annotations.removeFirst()
        XCTAssertTrue(review.refresh(from: source))
        XCTAssertTrue(review.selected.isEmpty)
        XCTAssertEqual(review.document(includesNotes: true).passageCount, 0)
    }

    func testSafeTemporaryFileMatchesPreviewIncludingFullLengthRecordsAndCanRetry() throws {
        let quote = String(repeating: "書", count: 12_000)
        let note = String(repeating: "聲", count: 20_000)
        let records = [passage(quote, "epubcfi(/6/2!/4/2)", note: note)] + (0..<500).map {
            passage("Saved line \($0)", "epubcfi(/6/4!/4/2/1:\($0))")
        }
        let source = book(records, title: "../長路:卷*一?/" + String(repeating: "書", count: 180))
        let document = AnnotationExportReview(book: source).document(includesNotes: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("blocked".utf8).write(to: root)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(try AnnotationExportFile(document: document, root: root))
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let file = try AnnotationExportFile(document: document, root: root)
        XCTAssertTrue(file.url.lastPathComponent.hasPrefix("-長路-卷-一--書"))
        XCTAssertTrue(file.url.lastPathComponent.hasSuffix(" - notes.md"))
        XCTAssertLessThan(file.url.lastPathComponent.utf8.count, 255)
        XCTAssertEqual(try Data(contentsOf: file.url), Data(document.markdown.utf8))
        XCTAssertEqual(document.passageCount, 501)
        XCTAssertTrue(document.markdown.contains(quote))
        XCTAssertTrue(document.markdown.contains(note))
        file.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.deletingLastPathComponent().path))
    }
}
