import XCTest
@testable import LeafReader

/// Placing a minutes portion's stop, without a rendered book: the spec's "Placing the stop"
/// checks that need only text.
final class PortionPlacerTests: XCTestCase {
    /// Text built from pieces, with the offsets a reader walk would report.
    private struct Text {
        var string = ""
        var paragraphEnds: [Int] = []
        var chapterEnds: [Int] = []
        var words = 0
        var length: Int { string.utf16.count }

        /// `count` words, a full stop every `sentence` words (0: none), a paragraph end every `paragraph` words (0: none).
        mutating func english(_ count: Int, sentence: Int = 10, paragraph: Int = 0, chapterAfter: Set<Int> = []) {
            for index in 1...count {
                if !string.isEmpty, !string.hasSuffix("\n") { string += " " }
                string += index % 3 == 0 ? "quiet" : (index % 3 == 1 ? "harbour" : "light")
                words += 1
                if sentence > 0, index % sentence == 0 { string += "." }
                if chapterAfter.contains(words) { chapterEnds.append(length) }
                if paragraph > 0, index % paragraph == 0, index < count { paragraphEnds.append(length); string += "\n" }
            }
        }
        /// `count` Han characters, a full stop 。 every `sentence` characters (0: none).
        mutating func chinese(_ count: Int, sentence: Int = 0) {
            let han = Array("城南旧事惠安馆我常常想那时候的北京冬阳底下骆驼队走过来伴着叮当铃声")
            for index in 1...count {
                string.append(han[index % han.count])
                if sentence > 0, index % sentence == 0 { string += "。" }
            }
        }
    }

    private func place(_ text: Text, minutes: Int = 10, reachesEnd: Bool = false) -> Placement {
        PortionPlacer.place(text: text.string, paragraphEnds: text.paragraphEnds, chapterEnds: text.chapterEnds, reachesEnd: reachesEnd,
                            minutes: minutes, latinPerMinute: 200, cjkPerMinute: 300)
    }

    private func words(before offset: Int, in text: Text) -> Int {
        let prefix = String(utf16CodeUnits: Array(text.string.utf16.prefix(offset)), count: offset)
        return prefix.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
    }

    func testTenMinutesAtTwoHundredWordsLooksNearTwoThousandWordsAndNeverPastThem() {
        var text = Text()
        text.english(3_000, sentence: 10, paragraph: 70)
        let placement = place(text)
        XCTAssertEqual(placement.kind, .paragraph, "With no chapter end, the last paragraph end in the last tenth")
        XCTAssertEqual(placement.latinWords, 1_960, "Paragraphs end every 70 words: 1,960 is the last before 2,000")
        XCTAssertEqual(words(before: placement.offset, in: text), 1_960)
        XCTAssertLessThanOrEqual(placement.latinWords, 2_000)
        XCTAssertEqual(placement.aboutMinutes, 10)
        XCTAssertEqual(placement.cjkCharacters, 0)
        XCTAssertFalse(placement.toEnd)
        XCTAssertTrue(text.paragraphEnds.contains(placement.offset))

        // However the amount and pace vary, the stop never costs more than the minutes.
        for minutes in [1, 3, 5, 15, 30] {
            let other = place(text, minutes: minutes)
            XCTAssertLessThanOrEqual(other.latinWords, minutes * 200, "\(minutes) min")
            XCTAssertLessThanOrEqual(other.aboutMinutes, minutes)
        }
    }

    func testAChapterEndingAtNinetyPercentIsTheStopAndOneJustPastTheAmountIsNot() {
        var text = Text()
        text.english(3_000, sentence: 10, paragraph: 50, chapterAfter: [1_800])
        let atNinety = place(text)
        XCTAssertEqual(atNinety.kind, .chapter)
        XCTAssertEqual(atNinety.latinWords, 1_800)
        XCTAssertEqual(atNinety.aboutMinutes, 9, "Shown as About 9 min")

        var justPast = Text()
        justPast.english(3_000, sentence: 10, paragraph: 50, chapterAfter: [2_010])
        let past = place(justPast)
        XCTAssertNotEqual(past.kind, .chapter, "Eleven minutes never replaces ten")
        XCTAssertEqual(past.latinWords, 2_000)
        XCTAssertEqual(past.kind, .paragraph)

        var early = Text()
        early.english(3_000, sentence: 10, paragraph: 50, chapterAfter: [1_500])
        XCTAssertEqual(place(early).kind, .paragraph, "A chapter end before the last fifth gives way to a later paragraph end")
        XCTAssertEqual(place(early).latinWords, 2_000)
    }

    func testALongParagraphFallsBackToASentenceEndThenToAWord() {
        var sentences = Text()
        sentences.english(3_000, sentence: 13)
        let sentence = place(sentences)
        XCTAssertEqual(sentence.kind, .sentence)
        XCTAssertEqual(sentence.latinWords, 1_989, "13 × 153")
        XCTAssertEqual(Array(sentences.string.utf16)[sentence.offset - 1], UInt16(UInt8(ascii: ".")))

        var unpunctuated = Text()
        unpunctuated.english(3_000, sentence: 0)
        let word = place(unpunctuated)
        XCTAssertEqual(word.kind, .word)
        XCTAssertEqual(word.latinWords, 2_000)
        XCTAssertEqual(words(before: word.offset, in: unpunctuated), 2_000)
        XCTAssertEqual(Array(unpunctuated.string.utf16)[word.offset], UInt16(UInt8(ascii: " ")), "Never inside a word")
    }

    func testChineseIsCountedInCharactersByTheTextItselfAndMixedTextUsesBoth() {
        var chinese = Text()
        chinese.chinese(4_000, sentence: 19)
        let placement = place(chinese)
        XCTAssertEqual(placement.latinWords, 0)
        XCTAssertEqual(placement.cjkCharacters, 2_983, "300 a minute: 157 sentences of 19 characters fit in 3,000")
        XCTAssertEqual(placement.kind, .sentence)
        XCTAssertEqual(placement.aboutMinutes, 10)
        XCTAssertEqual(Array(chinese.string.utf16)[placement.offset - 1], 0x3002, "After the full stop")

        var mixed = Text()
        mixed.english(1_000, sentence: 10)
        mixed.string += "\n"; mixed.paragraphEnds.append(mixed.length - 1)
        mixed.chinese(3_000, sentence: 15)
        let both = place(mixed)
        XCTAssertEqual(both.latinWords, 1_000, "Five minutes of English")
        XCTAssertEqual(both.cjkCharacters, 1_500, "and five of Chinese")
        XCTAssertEqual(both.aboutMinutes, 10)
    }

    func testAnUnpunctuatedChineseTextStillGetsAStop() {
        var text = Text()
        text.chinese(5_000)
        let placement = place(text)
        XCTAssertEqual(placement.kind, .word)
        XCTAssertEqual(placement.cjkCharacters, 3_000)
        XCTAssertEqual(placement.offset, 3_000)
    }

    func testTheEndOfTheBookInsideTheAmountIsToTheEnd() {
        var short = Text()
        short.english(600, sentence: 10, paragraph: 60)
        let end = place(short, reachesEnd: true)
        XCTAssertTrue(end.toEnd)
        XCTAssertEqual(end.offset, short.length)
        XCTAssertEqual(end.kind, .chapter)
        XCTAssertEqual(end.aboutMinutes, 3)

        // A one-page book: whatever is left is the portion.
        var page = Text()
        page.english(40, sentence: 8)
        XCTAssertTrue(place(page, reachesEnd: true).toEnd)

        // The end only counts when it is inside the amount.
        var long = Text()
        long.english(3_000, sentence: 10, paragraph: 70)
        XCTAssertFalse(place(long, reachesEnd: true).toEnd)

        // White space after the last word still ends the book there.
        var trailing = Text()
        trailing.english(100, sentence: 10)
        trailing.string += "\n\n"
        let end2 = place(trailing, reachesEnd: true)
        XCTAssertTrue(end2.toEnd)
        XCTAssertEqual(end2.offset, trailing.length)
    }

    func testSentenceEndsFollowTheReadAloudRules() {
        let text = #"Dr. Smith paid 3.50 dollars. She said "Stop." Then she left"#
        let ends = ReadAloudSentenceSplitter.sentenceEnds(in: text)
        let units = Array(text.utf16)
        let pieces = ends.map { String(utf16CodeUnits: Array(units[..<$0]), count: $0) }
        XCTAssertEqual(pieces, ["Dr. Smith paid 3.50 dollars.", #"Dr. Smith paid 3.50 dollars. She said "Stop.""#],
                       "Not after an abbreviation or inside a decimal; after the closing quote; not at a cut-off end")

        let chinese = "他说：“走吧。”我们就走了！还有"
        let chineseEnds = ReadAloudSentenceSplitter.sentenceEnds(in: chinese)
        XCTAssertEqual(chineseEnds.map { String(utf16CodeUnits: Array(chinese.utf16.prefix($0)), count: $0) }, ["他说：“走吧。”", "他说：“走吧。”我们就走了！"])
    }

    func testAStopNeverSplitsACharacterOutsideTheBasicPlane() {
        // 𠀀 and 𠀁 take two UTF-16 units each.
        let text = String(repeating: "𠀀𠀁", count: 2_000)
        let placement = PortionPlacer.place(text: text, paragraphEnds: [], chapterEnds: [], reachesEnd: false,
                                            minutes: 5, latinPerMinute: 200, cjkPerMinute: 300)
        XCTAssertEqual(placement.cjkCharacters, 1_500)
        XCTAssertEqual(placement.offset, 3_000)
        XCTAssertFalse(UTF16.isTrailSurrogate(Array(text.utf16)[placement.offset]))
    }

    func testAWordStopKeepsThePunctuationThatClosesTheWord() {
        let text = String(repeating: "one two, three four; ", count: 400)
        let placement = PortionPlacer.place(text: text, paragraphEnds: [], chapterEnds: [], reachesEnd: false,
                                            minutes: 1, latinPerMinute: 2, cjkPerMinute: 300)
        XCTAssertEqual(placement.latinWords, 2)
        XCTAssertEqual(String(text.prefix(placement.offset)), "one two,")
    }

    // MARK: Listening

    func testListeningPausesOnlyAfterAWholeSentence() throws {
        // 16 units a second: one minute is 960 units.
        var text = Text()
        text.english(1_000, sentence: 12)
        let spoken = PortionPlacer.placeSpoken(text: text.string, paragraphEnds: [], chapterEnds: [], reachesEnd: false,
                                               minutes: 1, latinUnitsPerSecond: 16, cjkUnitsPerSecond: 4.5)
        let fits = try XCTUnwrap(spoken.fits)
        XCTAssertNil(spoken.longer)
        XCTAssertEqual(fits.kind, .sentence)
        XCTAssertLessThanOrEqual(fits.offset, 960)
        XCTAssertEqual(Array(text.string.utf16)[fits.offset - 1], UInt16(UInt8(ascii: ".")))
        XCTAssertGreaterThan(fits.offset, 960 - 100, "The last sentence that fits, not an earlier one")
    }

    func testWhenNoWholeSentenceFitsTheFirstSentenceEndIsOfferedAsLonger() throws {
        var text = Text()
        text.english(400, sentence: 300)
        let spoken = PortionPlacer.placeSpoken(text: text.string, paragraphEnds: [], chapterEnds: [], reachesEnd: false,
                                               minutes: 1, latinUnitsPerSecond: 16, cjkUnitsPerSecond: 4.5)
        XCTAssertNil(spoken.fits)
        let longer = try XCTUnwrap(spoken.longer)
        XCTAssertEqual(longer.kind, .sentence)
        XCTAssertEqual(longer.latinWords, 300)
        XCTAssertGreaterThan(longer.aboutMinutes, 1, "It carries its own estimate")

        let chinese = String(repeating: "城南旧事惠安馆", count: 100) + "。" + String(repeating: "冬阳", count: 50)
        let cjk = PortionPlacer.placeSpoken(text: chinese, paragraphEnds: [], chapterEnds: [], reachesEnd: false,
                                            minutes: 1, latinUnitsPerSecond: 16, cjkUnitsPerSecond: 4.5)
        XCTAssertNil(cjk.fits, "Chinese speaks at its own, slower pace: 270 characters a minute")
        XCTAssertEqual(cjk.longer?.offset, 701)
    }

    func testListeningToTheEndOfTheBook() {
        var text = Text()
        text.english(50, sentence: 10)
        let spoken = PortionPlacer.placeSpoken(text: text.string, paragraphEnds: [], chapterEnds: [], reachesEnd: true,
                                               minutes: 5, latinUnitsPerSecond: 16, cjkUnitsPerSecond: 4.5)
        XCTAssertEqual(spoken.fits?.toEnd, true)
        XCTAssertEqual(spoken.fits?.offset, text.length)
    }
}
