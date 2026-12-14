import SwiftUI
import XCTest
@testable import LeafReader

final class LibraryGridSizeTests: XCTestCase {
    func testPortraitAndLandscapeColumns() {
        for width: CGFloat in [327, 342, 392] {
            XCTAssertEqual(counts(width, .large), [2, 3, 4])
            XCTAssertEqual(counts(width, .xxxLarge), [2, 3, 4])
        }
        XCTAssertEqual(counts(740, .large), [4, 6, 9])
        XCTAssertEqual(counts(80, .large), [1, 1, 1])
    }

    func testAccessibilitySizesReflowWithAvailableWidth() {
        XCTAssertEqual(counts(342, .accessibility1), [1, 2, 2])
        XCTAssertEqual(counts(392, .accessibility1), [1, 2, 3])
        XCTAssertEqual(counts(342, .accessibility5), [1, 1, 2])
        XCTAssertEqual(counts(392, .accessibility5), [1, 1, 2])
        XCTAssertEqual(counts(740, .accessibility5), [2, 3, 4])
    }

    @MainActor func testChoicePersistsLocallyAndStaysOutsideSync() throws {
        let name = "LibraryGridSizeTests." + UUID().uuidString
        let otherName = name + ".other"
        let key = LibraryGridSize.defaultsKey
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let otherDevice = try XCTUnwrap(UserDefaults(suiteName: otherName))
        defer {
            defaults.removePersistentDomain(forName: name)
            otherDevice.removePersistentDomain(forName: otherName)
        }
        let selection = AppStorage(wrappedValue: LibraryGridSize.large, key, store: defaults)
        XCTAssertEqual(selection.wrappedValue, .large)
        selection.wrappedValue = .small
        let reopened = AppStorage(wrappedValue: LibraryGridSize.large, key, store: UserDefaults(suiteName: name))
        XCTAssertEqual(reopened.wrappedValue, .small)
        XCTAssertNil(otherDevice.object(forKey: key))
        XCTAssertFalse(SyncedSettings.keys.contains(key))
    }

    private func counts(_ width: CGFloat, _ size: DynamicTypeSize) -> [Int] {
        LibraryGridSize.allCases.map { $0.columnCount(width: width, textSize: size) }
    }
}
