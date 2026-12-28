import SwiftUI
import XCTest
@testable import LeafReader

final class ReaderChatSizingTests: XCTestCase {
    func testMeasuredChromePreservesTheExistingOverlayGaps() {
        let shown = ReaderControlInsets(showsControls: true, headerHeight: 49, footerHeight: 97,
                                       audioHeight: 85.5, returnPillHeight: 40)
        XCTAssertEqual(shown.launcherBottom, 112)
        XCTAssertEqual(shown.playerBottom, 112)
        XCTAssertEqual(shown.playerTopWithChat, 68)
        XCTAssertEqual(shown.pillBottom, 196)
        XCTAssertEqual(shown.nextVolumeBottom, 252)

        let hidden = ReaderControlInsets(showsControls: false, headerHeight: 49, footerHeight: 97,
                                        audioHeight: 85.5, returnPillHeight: 40)
        XCTAssertEqual(hidden.launcherBottom, shown.launcherBottom)
        XCTAssertEqual(hidden.playerBottom, 12)
        XCTAssertEqual(hidden.playerTopWithChat, 8)
        XCTAssertEqual(hidden.pillBottom, 104)
        XCTAssertEqual(hidden.nextVolumeBottom, 156)
    }

    func testTheWayBackPillsCloseAreaTakesOnlyFreeRoom() {
        func insets(_ shown: Bool, audio: CGFloat? = nil, pill: CGFloat = 40, overflow: CGFloat = 0) -> ReaderControlInsets {
            ReaderControlInsets(showsControls: shown, headerHeight: 49, footerHeight: 97, audioHeight: audio, returnPillHeight: pill, footerOverflow: overflow)
        }
        func reach(_ insets: ReaderControlInsets, pill: CGFloat = 40) -> EdgeInsets {
            ReaderReturnPillClose.reach(pillHeight: pill, roomBelow: insets.pillRoomBelow)
        }
        // Down to the footer, but not onto it, also where large text has grown into the gap.
        XCTAssertEqual(reach(insets(true)), EdgeInsets(top: 12, leading: 0, bottom: 15, trailing: 14))
        XCTAssertEqual(reach(insets(true, overflow: 9)).bottom, 6)
        XCTAssertEqual(reach(insets(true, overflow: 30)).bottom, 0)
        // Down to the safe area with the controls hidden; the hidden footer takes nothing.
        XCTAssertEqual(reach(insets(false, overflow: 9)).bottom, 20)
        // The pill rests on the player: only up, and still 56 points high.
        XCTAssertEqual(reach(insets(true, audio: 85.5)), EdgeInsets(top: 16, leading: 0, bottom: 0, trailing: 14))
        // With the controls hidden it floats a little above the player.
        XCTAssertEqual(reach(insets(false, audio: 85.5)), EdgeInsets(top: 12, leading: 0, bottom: 6.5, trailing: 14))
        XCTAssertEqual(reach(insets(true, audio: 85.5), pill: 90).top, 12)
        // The next volume's card keeps clear of it, 12 points above the pill as before without the player.
        for (state, gap) in [(insets(true), 12.0), (insets(false), 12), (insets(true, audio: 85.5), 16), (insets(false, audio: 85.5), 12)] {
            XCTAssertEqual(state.nextVolumeBottom - state.pillBottom - 40, gap)
            XCTAssertGreaterThanOrEqual(state.nextVolumeBottom - state.pillBottom - 40, reach(state).top)
        }
        // Under the header, or over a panel that has come too near, it gives way.
        XCTAssertEqual(ReaderReturnPillClose.reach(pillHeight: 40, roomBelow: 0, roomAbove: 5), EdgeInsets(top: 5, leading: 0, bottom: 0, trailing: 14))
        XCTAssertEqual(ReaderReturnPillClose.reach(pillHeight: 40, roomBelow: -10, roomAbove: 20), EdgeInsets(top: 16, leading: 0, bottom: 0, trailing: 14))
        // It never gets lower than 44 points.
        XCTAssertEqual(ReaderReturnPillClose.reach(pillHeight: 40, roomBelow: 0, roomAbove: 2).top, 4)
        XCTAssertEqual(ReaderReturnPillClose.reach(pillHeight: 40, roomBelow: -10, roomAbove: -3).top, 4)
        XCTAssertEqual(ReaderReturnPillClose.reach(pillHeight: 40, roomBelow: 6, roomAbove: -3).top, 0)
        XCTAssertGreaterThanOrEqual(ReaderReturnPillClose.column + ReaderReturnPillClose.trailing, 56)
    }

    func testReaderOverlaysFollowMeasuredHeightAndKeepTheSavedLauncherPosition() {
        let original = ReaderControlInsets(showsControls: true, headerHeight: 49, footerHeight: 97,
                                           audioHeight: 85.5, returnPillHeight: 40)
        let expanded = ReaderControlInsets(showsControls: true, headerHeight: 61, footerHeight: 129,
                                           audioHeight: 93.5, returnPillHeight: 50)
        XCTAssertEqual(expanded.playerTopWithChat - original.playerTopWithChat, 12)
        XCTAssertEqual(expanded.playerBottom - original.playerBottom, 32)
        XCTAssertEqual(expanded.pillBottom - original.pillBottom, 32 + 8)
        XCTAssertEqual(expanded.nextVolumeBottom - original.nextVolumeBottom, 32 + 8 + 10 - 4)

        let size = CGSize(width: 402, height: 780)
        let launcher = ReaderChatPlacement.center(x: -1, y: -1, in: size, bottom: original.launcherBottom)
        let movedDefault = ReaderChatPlacement.center(x: -1, y: -1, in: size, bottom: expanded.launcherBottom)
        XCTAssertEqual(launcher.y - movedDefault.y, 32)
        let saved = ReaderChatPlacement.normalized(launcher, in: size)
        let restored = ReaderChatPlacement.center(x: saved.x, y: saved.y, in: size, bottom: expanded.launcherBottom)
        XCTAssertEqual(restored.x, launcher.x, accuracy: 0.01)
        XCTAssertEqual(restored.y, launcher.y, accuracy: 0.01)
    }

    func testDefaultAndUserSizeLeaveTheBookVisible() {
        XCTAssertEqual(height(1.0 / 3), 800.0 / 3, accuracy: 0.1)
        XCTAssertEqual(height(0.6), 480, accuracy: 0.1)
        XCTAssertEqual(height(0.01), 200, accuracy: 0.1)
        XCTAssertEqual(height(0.01, selection: true), 260, accuracy: 0.1)
        XCTAssertLessThan(height(5), 800 - 100)
    }
    func testKeyboardCapsHeightWithoutChangingTheReadingPreference() {
        let saved = 0.6
        let typing = height(saved, available: 400, composing: true)
        XCTAssertLessThan(typing + 16, 400)
        XCTAssertGreaterThanOrEqual(typing, 176, "An expanded composer keeps room for history")
        XCTAssertGreaterThanOrEqual(400 - typing - 16, 208, "Maximum typing height leaves readable book text")
        XCTAssertEqual(height(saved), 480, accuracy: 0.1, "Hiding the keyboard restores the preferred reading height")
        XCTAssertEqual(height(-1, available: 400, composing: true), 176, accuracy: 0.1)
        XCTAssertEqual(height(-1, available: 400, composing: true, selection: true), 176, accuracy: 0.1)
    }
    func testRotationRetainsFractionAndFitsCompactKeyboardViewport() {
        let fraction = 0.6
        XCTAssertEqual(height(fraction, full: 340, available: 340), 204, accuracy: 0.1)
        let limits = ReaderChatSizing.bounds(fullHeight: 340, availableHeight: 160, composing: true, hasSelection: true)
        XCTAssertGreaterThanOrEqual(limits.lowerBound, 126)
        XCTAssertLessThanOrEqual(height(fraction, full: 340, available: 160, composing: true, selection: true) + 16, 160)
        XCTAssertEqual(height(fraction), 480, accuracy: 0.1)
    }
    func testStalePreferencesAndTransientTinyViewportStayWithinBounds() {
        XCTAssertEqual(height(.nan), height(1.0 / 3))
        XCTAssertEqual(height(.infinity), height(1.0 / 3))
        XCTAssertEqual(height(0), height(1.0 / 3))
        XCTAssertEqual(height(0.8, available: 0), 0)
        XCTAssertLessThanOrEqual(height(0.8, available: 100, selection: true), 84)
    }
    func testComposingMinimumKeepsRoomForMessagesAndBookAcrossViewports() {
        for selection in [false, true] {
            for (full, available) in [(CGFloat(800), CGFloat(400)), (932, 510), (393, 210), (340, 160)] {
                let value = height(0.01, full: full, available: available, composing: true, selection: selection)
                // A compact header+composer uses106pt; leave at least one readable line.
                XCTAssertGreaterThanOrEqual(value - 106, 20)
                XCTAssertGreaterThanOrEqual(available - value - 16, available * 0.1)
            }
        }
    }
    func testIndependentKeyboardPreferenceRestoresAfterRotationAndSelectionChanges() {
        let reading = 0.55, typing = 0.38
        XCTAssertEqual(height(reading), 440, accuracy: 0.1)
        XCTAssertEqual(height(typing, available: 450, composing: true), 226, accuracy: 0.1)
        _ = height(typing, full: 393, available: 210, composing: true, selection: true)
        XCTAssertEqual(height(typing, available: 450, composing: true, selection: true), 226, accuracy: 0.1)
        XCTAssertEqual(height(reading), 440, accuracy: 0.1)
    }
    func testCompactStoppedReplyReservesHistoryAboveItsNotice() {
        for fraction in [0.01, ReaderChatSizing.dockedReadingFraction] {
            let value = ReaderChatSizing.height(fraction: fraction, fullHeight: 393, availableHeight: 393,
                composing: false, hasSelection: false, hasStatus: true)
            XCTAssertGreaterThanOrEqual(value - 106 - 34, 30, "Leave message lines beyond the compact header, composer and notice")
            XCTAssertGreaterThan(393 - value, 200, "Keep the book visible in landscape")
        }
    }
    private func height(_ fraction: Double, full: CGFloat = 800, available: CGFloat = 800, composing: Bool = false, selection: Bool = false) -> CGFloat {
        ReaderChatSizing.height(fraction: fraction, fullHeight: full, availableHeight: available, composing: composing, hasSelection: selection)
    }
}
