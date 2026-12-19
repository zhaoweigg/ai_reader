import XCTest

/// What the built app carries for Apple's upload check. `docs/testflight.md` explains each entry.
final class BuiltAppTests: XCTestCase {
    func testThePrivacyManifestIsAtTheTopOfTheAppWithAReasonForEachAPI() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, Bundle.main.bundleURL.standardizedFileURL)
        let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((manifest["NSPrivacyTrackingDomains"] as? [Any])?.count, 0)
        XCTAssertEqual((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        let types = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let reasons = Dictionary(uniqueKeysWithValues: types.compactMap { type in
            (type["NSPrivacyAccessedAPIType"] as? String).map { ($0, type["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? []) }
        })
        XCTAssertEqual(reasons, ["NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
                                 "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
                                 "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1"]])
    }

    func testTheNameAndTheEncryptionKey() {
        // Tests run in Debug, which keeps the name Leaf; only the TestFlight configuration changes it.
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Leaf")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool, false)
    }
}
