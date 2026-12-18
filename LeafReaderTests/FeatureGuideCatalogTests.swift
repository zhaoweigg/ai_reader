import Foundation
import XCTest
@testable import LeafReader

final class FeatureGuideCatalogTests: XCTestCase {
    func testLoadsFixtureFromTestBundle() throws {
        let catalog = try load()
        XCTAssertEqual(catalog.orderedAreas.map(\.id), ["overview", "history", "goals", "listen", "sync", "settings"])
        XCTAssertEqual(catalog.entries.count, 7)
        XCTAssertEqual(catalog.entries(in: "listen").map(\.id), ["listen.start"])
        XCTAssertEqual(catalog.entry(id: "listen.start")?.searchWords["zh-Hans"], ["朗读"])
        XCTAssertEqual(catalog.entry(id: "history.recording")?.searchWords["zh-Hans"], ["阅读时间"])
        XCTAssertEqual(catalog.entry(id: "listen.start")?.related, ["history.recording"])
        XCTAssertEqual(catalog.entry(id: "goals.setup")?.destination?.presentation, .sheet)
        XCTAssertEqual(FeatureGuideDestination.allCases.filter { $0.presentation == .push }.count, 8)
        for help in FeatureGuideHelp.allCases {
            XCTAssertEqual(catalog.entry(id: help.entryID)?.destination, help.destination)
        }
    }

    func testLongVisiblePrivacyCopyAndStructuredDisclosure() throws {
        let catalog = try load()
        let copy = try XCTUnwrap(catalog.entry(id: "sync.icloud")?.english)
        XCTAssertEqual(copy.sent?.map(\.label), ["Synthetic transfer"])
        XCTAssertEqual(copy.kept.map(\.label), ["Synthetic record", "Synthetic retention", "Synthetic deletion"])
        XCTAssertNil(catalog.entry(id: "listen.start")?.english.sent)
        let detail = try XCTUnwrap(copy.moreDetail)
        guard case let .stack(heading, values) = detail.last else {
            return XCTFail("Expected the fixture stack after a paragraph")
        }
        XCTAssertEqual(heading, "Synthetic display example")
        XCTAssertEqual(values.map(\.label), ["First example", "Second example"])
    }

    func testOrdersVersionsNumericallyAndRejectsMalformedVersions() throws {
        XCTAssertLessThan(try XCTUnwrap(FeatureGuideVersion("1.9.0")), try XCTUnwrap(FeatureGuideVersion("1.10.0")))
        XCTAssertLessThan(try XCTUnwrap(FeatureGuideVersion("1.10.9")), try XCTUnwrap(FeatureGuideVersion("1.10.10")))
        for malformed in ["1.09.0", "1.9", "1.9.0.0", " 1.9.0", "+1.9.0", "1..0", "1.９.0"] {
            XCTAssertNil(FeatureGuideVersion(malformed), malformed)
        }
    }

    func testSelectsThreeNewCanonicalEntriesInStableOrder() throws {
        let catalog = try load()
        XCTAssertNil(catalog.entry(id: "ai.settings")?.firstVersion)
        XCTAssertEqual(catalog.entry(id: "history.explanation")?.canonicalFeatureID, "history.recording")
        XCTAssertEqual(catalog.newEntries.map(\.id), ["history.recording", "goals.setup", "listen.start"])
    }

    func testRejectsBrokenData() throws {
        let cases: [(filename: String, old: String, new: String, expected: String)] = [
            ("listen.json", "history.recording", "history.missing", "listen.start.related"),
            ("settings.json", "ai.settings", "settings.other", "ai.settings.destination"),
            ("history.json", "history.explanation", "history.recording", "history.recording.id"),
            ("history.json", "\"canonicalFeatureID\": \"history.recording\"", "\"canonicalFeatureID\": \"history.explanation\"", "history.explanation.canonicalFeatureID"),
            ("listen.json", "\"zh-Hans\"", "\"ja\"", "listen.start.searchWords"),
            ("goals.json", "\"destination\": \"goals\"", "\"destination\": \"unsupported\"", "destination"),
            ("sync.json", "\"label\": \"Synthetic transfer\"", "\"label\": \" \"", "sync.icloud.copy.en"),
            ("sync.json", "\"kind\": \"stack\"", "\"kind\": \"table\"", "kind"),
            ("manifest.json", "\"listen.json\"", "\"../listen.json\"", "listen.file"),
            ("listen.json", "\"firstVersion\": \"1.9.0\"", "\"firstVersion\": \"999.0.0\"", "listen.start.firstVersion"),
        ]
        for test in cases {
            XCTAssertThrowsError(try load(replacing: (test.filename, test.old, test.new)), test.filename) { error in
                XCTAssertTrue(String(describing: error).contains(test.expected) ||
                    error.localizedDescription.contains(test.expected), "\(test.filename): \(error)")
            }
        }
    }

    private func load(replacing replacement: (file: String, old: String, new: String)? = nil) throws -> FeatureGuideCatalog {
        let bundle = Bundle(for: Self.self)
        let directory = try XCTUnwrap(bundle.resourceURL?.appendingPathComponent("Fixtures/FeatureGuide", isDirectory: true))
        let shortVersion = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let version = try XCTUnwrap(FeatureGuideVersion(shortVersion))
        guard let replacement else {
            return try FeatureGuideCatalog.load(from: directory, appVersion: version)
        }

        func data(_ filename: String) throws -> Data {
            let file = directory.appendingPathComponent(filename)
            if filename != replacement.file { return try Data(contentsOf: file) }
            let original = try String(contentsOf: file, encoding: .utf8)
            XCTAssertTrue(original.contains(replacement.old), filename)
            return Data(original.replacingOccurrences(of: replacement.old, with: replacement.new).utf8)
        }

        return try FeatureGuideCatalog.decode(manifest: data("manifest.json"), appVersion: version, areaData: data)
    }
}
