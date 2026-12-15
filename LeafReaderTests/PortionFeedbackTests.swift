import XCTest
@testable import LeafReader

@MainActor
final class PortionFeedbackTests: XCTestCase {
    private func withFeedback(_ test: (PortionFeedback, UserDefaults) throws -> Void) throws {
        let suite = "PortionFeedbackTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try test(PortionFeedback(defaults: defaults), defaults)
    }

    private func portion(amount: PortionAmount = .minutes(10), script: PortionScript? = .latin,
                         passed: Bool = true, spoken: Bool = false, toEnd: Bool = false) -> TodaysPortion {
        let now = Date()
        return TodaysPortion(id: UUID(), planID: UUID(), planRevision: 1, basis: .plan,
                             day: PortionDay(year: 2026, month: 12, day: 14), timeZone: "UTC", madeAt: now,
                             amount: amount, from: PortionPlace(locator: "start", progress: 0),
                             stop: PortionPlace(locator: "stop", progress: 0.25), toEnd: toEnd, aboutMinutes: 9,
                             spoken: spoken, passedAt: passed ? now : nil, script: script)
    }

    func testReadingThroughTheStopQueuesOneQuestionForTheNextSheet() throws {
        try withFeedback { feedback, defaults in
            let reached = portion(amount: .minutes(15))
            XCTAssertNil(feedback.takeQuestionForNextPortion())
            feedback.recordPass(reached, byReading: true)
            XCTAssertEqual(defaults.integer(forKey: PortionSettings.askedLatinKey), 0)

            // A new reader or app session still has the locally pending question.
            let reopened = PortionFeedback(defaults: defaults)
            let question = try XCTUnwrap(reopened.takeQuestionForNextPortion())
            XCTAssertEqual(question.portionID, reached.id)
            XCTAssertEqual(question.minutes, 15, "Use the chosen amount, not the rounded estimate")
            XCTAssertEqual(question.script, .latin)
            XCTAssertEqual(defaults.integer(forKey: PortionSettings.askedLatinKey), 1)
            XCTAssertNil(feedback.takeQuestionForNextPortion())
        }
    }

    func testOnlyMinutesReachedByReadingCanAsk() throws {
        try withFeedback { feedback, defaults in
            let examples: [(String, TodaysPortion, Bool)] = [
                ("unreached", portion(passed: false), true),
                ("pages", portion(amount: .pages(4)), true),
                ("date", portion(amount: .finishBy(PortionDay(year: 2026, month: 12, day: 15))), true),
                ("spoken", portion(spoken: true), true),
                ("mixed or unknown", portion(script: nil), true),
                ("book ended", portion(toEnd: true), true),
                ("jumped over", portion(), false)
            ]
            for (reason, portion, byReading) in examples {
                feedback.recordPass(portion, byReading: byReading)
                XCTAssertNil(feedback.takeQuestionForNextPortion(), reason)
            }
            XCTAssertEqual(defaults.integer(forKey: PortionSettings.askedLatinKey), 0)
        }
    }

    func testTheLastReachedMinutesPortionReplacesThePendingQuestion() throws {
        try withFeedback { feedback, _ in
            feedback.recordPass(portion(), byReading: true)
            let mostRecent = portion(script: .cjk)
            feedback.recordPass(mostRecent, byReading: true)
            XCTAssertEqual(feedback.takeQuestionForNextPortion()?.portionID, mostRecent.id)

            feedback.recordPass(portion(), byReading: true)
            feedback.recordPass(portion(script: nil), byReading: true)
            XCTAssertNil(feedback.takeQuestionForNextPortion(), "An older portion does not stand in for the mixed one")
        }
    }

    func testDismissAndAboutRightBothCountTowardEachScriptsOwnLimit() throws {
        try withFeedback { feedback, defaults in
            for (script, key) in [(PortionScript.latin, PortionSettings.askedLatinKey), (.cjk, PortionSettings.askedCJKKey)] {
                for count in 1...3 {
                    feedback.recordPass(portion(script: script), byReading: true)
                    let question = try XCTUnwrap(feedback.takeQuestionForNextPortion())
                    XCTAssertFalse(feedback.answer(count == 1 ? .aboutRight : .dismiss, to: question))
                    XCTAssertEqual(defaults.integer(forKey: key), count)
                }
                feedback.recordPass(portion(script: script), byReading: true)
                XCTAssertNil(feedback.takeQuestionForNextPortion())
                XCTAssertEqual(defaults.integer(forKey: key), 3)
            }
            XCTAssertEqual(PortionSettings.latinPace(defaults), 200)
            XCTAssertEqual(PortionSettings.cjkPace(defaults), 300)
        }
    }

    func testLessAndMoreChangeOnlyTheQuestionedScriptsPaceByFifteenPercent() throws {
        try withFeedback { feedback, defaults in
            feedback.recordPass(portion(), byReading: true)
            XCTAssertTrue(feedback.answer(.lessText, to: try XCTUnwrap(feedback.takeQuestionForNextPortion())))
            XCTAssertEqual(PortionSettings.latinPace(defaults), 170, accuracy: 0.0001)
            XCTAssertEqual(PortionSettings.cjkPace(defaults), 300)

            feedback.recordPass(portion(script: .cjk), byReading: true)
            XCTAssertTrue(feedback.answer(.moreText, to: try XCTUnwrap(feedback.takeQuestionForNextPortion())))
            XCTAssertEqual(PortionSettings.cjkPace(defaults), 345, accuracy: 0.0001)
            XCTAssertEqual(PortionSettings.latinPace(defaults), 170, accuracy: 0.0001)
        }
    }

    func testManualEditsAndCorrectionsShareTheApprovedBounds() throws {
        try withFeedback { feedback, defaults in
            for (script, maximum) in [(PortionScript.latin, 600.0), (.cjk, 900.0)] {
                PortionSettings.setPace(1, for: script, in: defaults)
                XCTAssertEqual(PortionSettings.pace(script, in: defaults), 50)
                PortionSettings.setPace(2_000, for: script, in: defaults)
                XCTAssertEqual(PortionSettings.pace(script, in: defaults), maximum)

                PortionSettings.setPace(55, for: script, in: defaults)
                feedback.recordPass(portion(script: script), byReading: true)
                feedback.answer(.lessText, to: try XCTUnwrap(feedback.takeQuestionForNextPortion()))
                XCTAssertEqual(PortionSettings.pace(script, in: defaults), 50)

                PortionSettings.setPace(maximum - 20, for: script, in: defaults)
                feedback.recordPass(portion(script: script), byReading: true)
                feedback.answer(.moreText, to: try XCTUnwrap(feedback.takeQuestionForNextPortion()))
                XCTAssertEqual(PortionSettings.pace(script, in: defaults), maximum)
            }
        }
    }

    func testAnExistingPositivePaceCanBeReadAndTheNextCorrectionIsBounded() throws {
        try withFeedback { feedback, defaults in
            defaults.set("30", forKey: PortionSettings.latinPaceKey)
            XCTAssertEqual(PortionSettings.latinPace(defaults), 30)
            feedback.recordPass(portion(), byReading: true)
            feedback.answer(.moreText, to: try XCTUnwrap(feedback.takeQuestionForNextPortion()))
            XCTAssertEqual(PortionSettings.latinPace(defaults), 50)
        }
    }

    func testOneScriptRequiresAtLeastNinetyPercentOfTheEstimatedTime() {
        func script(latinWords: Int, cjkCharacters: Int) -> PortionScript? {
            let placement = Placement(offset: 200, kind: .paragraph, aboutMinutes: 1,
                                      latinWords: latinWords, cjkCharacters: cjkCharacters, toEnd: false)
            return PortionFeedback.script(for: placement, latinPerMinute: 200, cjkPerMinute: 300)
        }
        XCTAssertEqual(script(latinWords: 90, cjkCharacters: 15), .latin, "90% of time, even with only 86% of the tokens")
        XCTAssertEqual(script(latinWords: 10, cjkCharacters: 135), .cjk)
        XCTAssertNil(script(latinWords: 89, cjkCharacters: 15))
        XCTAssertNil(script(latinWords: 10, cjkCharacters: 134))
        XCTAssertNil(script(latinWords: 0, cjkCharacters: 0))
    }

    func testOlderRecordsDecodeWithoutAScript() throws {
        var original = portion(script: nil)
        let oldData = try JSONEncoder().encode(original)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        XCTAssertNil(object["script"])
        XCTAssertEqual(try JSONDecoder().decode(TodaysPortion.self, from: oldData), original)

        original.script = .cjk
        let newData = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(TodaysPortion.self, from: newData), original)
    }
}
