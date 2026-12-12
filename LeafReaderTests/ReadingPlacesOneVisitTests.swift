import CoreLocation
import XCTest
@testable import LeafReader

/// Where I read: one visit per book, per place as its pin shows it, per day and mode, whatever
/// positions the openings had and however the fixes drifted, in journals of any revision.
@MainActor
final class ReadingPlacesOneVisitTests: XCTestCase {
    private static let bothell = AreaLabel(city: "Bothell", region: "Washington", country: "United States", countryCode: "US")

    override func setUp() {
        super.setUp()
        let namer = ReadingPlaceJournal.namer
        ReadingPlaceJournal.namer = { _, _ in Self.bothell }
        addTeardownBlock { ReadingPlaceJournal.namer = namer }
    }

    /// The owner's book, 请勿考试时渡劫, as Leaf 1.63.2 wrote it on the simulator
    /// (build/owner replay OR-1b: four openings at 0 % in Bothell, each placed by one fix, the
    /// page after it read with no place). One fix drifted two kilometres north, into an area
    /// that does not touch the others but is still Bothell: on 1.64.0 and 1.64.1 that left the
    /// owner's three Bothell rows of "Dec 11 · Ch. 1, 0%".
    private func ownerJournal() throws -> URL {
        let fixture = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "OwnerBothellJournal.json", withExtension: nil, subdirectory: "Fixtures"))
        let directory = ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: directory.appendingPathComponent("journal.json"))
        return directory
    }
    private static let book = "02244507674ce548eb6950fe87137bfb4d7d01b60783a8407de73b46a33e1333"

    func testTheOwnersDriftedBothellOpeningsAreOneVisitAndAreSavedSo() throws {
        let directory = try ownerJournal()
        let journal = ReadingPlaceJournal(directory: directory)
        let visits = journal.visits(for: Self.book)
        XCTAssertEqual(visits.filter { $0.areaID != nil }.count, 1, "One Bothell visit: \(visits.map { ($0.order, $0.areaID ?? "-") })")
        XCTAssertEqual(visits.map { $0.areaID == nil }, [false, true], "The Bothell visit, then the last page with no place")
        let bothell = try XCTUnwrap(visits.first)
        XCTAssertEqual(bothell.range.startFraction, 0.000_427, accuracy: 0.000_001, "From the title page where the first opening began")
        XCTAssertEqual(bothell.range.endFraction, 0.004_126, accuracy: 0.000_001)
        XCTAssertEqual(journal.contents.placeNames, ReadingPlaceJournal.placeNamesRevision)
        // Saved merged: the file says so, and opening it again changes nothing.
        let stored = try JSONDecoder().decode(ReadingPlaceJournal.Contents.self, from: Data(contentsOf: directory.appendingPathComponent("journal.json")))
        XCTAssertEqual(stored.visits.count, 2)
        XCTAssertEqual(ReadingPlaceJournal(directory: directory).contents, journal.contents)
    }

    /// A recovery copy made before the merge, restored on another device or after reinstalling,
    /// cannot bring the separate rows back.
    func testARecoveryCopyOfTheUnmergedJournalRestoresAsOneVisit() throws {
        let directory = try ownerJournal()
        var unmerged = try JSONDecoder().decode(ReadingPlaceJournal.Contents.self, from: Data(contentsOf: directory.appendingPathComponent("journal.json")))
        unmerged.recovery = nil
        let copy = ReadingPlacesRecoveryCopy(device: UUID(), savedAt: Date(), revision: 15, resetVersion: 0, erasedVisits: [], snapshot: unmerged)
        // Into this device's merged journal.
        let merged = ReadingPlaceJournal(directory: directory)
        try merged.restore(copy, localDevice: UUID())
        XCTAssertEqual(merged.visits(for: Self.book).filter { $0.areaID != nil }.count, 1)
        XCTAssertEqual(ReadingPlaceJournal(directory: directory).visits(for: Self.book).filter { $0.areaID != nil }.count, 1, "And saved so")
        // Into a new install's empty journal.
        let fresh = ReadingPlaceJournal(directory: ReadingPlaceJournal.directory(in: try temporaryFolder("LeafPlaces")))
        try fresh.restore(copy, localDevice: UUID())
        XCTAssertEqual(fresh.visits(for: Self.book).filter { $0.areaID != nil }.count, 1)
    }
}
