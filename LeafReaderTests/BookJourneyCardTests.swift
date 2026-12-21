import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LeafReader

@MainActor
final class BookJourneyCardTests: XCTestCase {
    private let english = BookJourneyCardWording(language: OfflineMapLanguage(locale: Locale(identifier: "en")))
    private let edition = "card-ferry"

    private func sources() throws -> (ReadingPlaceJournal, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let library = LibraryStore(root: root, seedSamples: false)
        let journal = ReadingPlaceJournal()
        UITestJourneyFixture.seed(journal, fingerprints: [UITestJourneyFixture.nightFerry: edition])
        return (journal, library)
    }

    func testRecipientGetsOneNamedPNGWithExactlyThePreviewedBytesAndNoPrivateMetadata() async throws {
        let (journal, library) = try sources()
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        let card = try XCTUnwrap(BookJourneyCardRenderer.render(journey.card, wording: english))
        XCTAssertEqual(card.image.size, CGSize(width: 1248, height: 1560))
        let activity = BookJourneyShareActivity(png: card.png) { true }
        let providers = activity.configuration().itemProvidersForActivityItemsConfiguration
        XCTAssertEqual(providers.count, 1)
        let provider = try XCTUnwrap(providers.first)
        XCTAssertEqual(provider.suggestedName, "Book journey.png")
        XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.png.identifier])
        let (filename, data) = try await file(from: provider)
        XCTAssertEqual(filename, "Book journey.png")
        XCTAssertEqual(data, card.png)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth as String] as? Int, 1248)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight as String] as? Int, 1560)
        let tags = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag] ?? []
        XCTAssertTrue(tags.isEmpty, "\(tags)")
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyTIFFDictionary] {
            XCTAssertNil(properties[key as String], "\(key)")
        }
        let png = properties[kCGImagePropertyPNGDictionary as String] as? [String: Any] ?? [:]
        XCTAssertTrue(Set(png.keys).isSubset(of: ["Chromaticities", "Gamma", "InterlaceType", "sRGBIntent", "PixelsPerUnitX",
                                                 "PixelsPerUnitY", "XPixelsPerMeter", "YPixelsPerMeter"]), "\(png)")
        XCTAssertTrue(card.accessibilityLabel.contains("5 days with this book"))
        XCTAssertTrue(card.accessibilityLabel.contains("Ch. 12"))
        for privateName in ["Kyoto", "Tokyo", "Café by the river", "November"] {
            XCTAssertFalse(card.accessibilityLabel.contains(privateName))
        }
        let artifact = XCTAttachment(data: data, uniformTypeIdentifier: UTType.png.identifier)
        artifact.name = filename
        artifact.lifetime = .keepAlways
        add(artifact)
    }

    func testRemovingOnlyThePlacesLeavesThePNGIdentical() throws {
        let (journal, library) = try sources()
        let before = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        for visit in journal.visits(for: edition) {
            var unplaced = visit
            unplaced.areaID = nil
            journal.record(unplaced)
        }
        let after = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        XCTAssertNotEqual(before.fingerprint, after.fingerprint)
        XCTAssertFalse(after.hasPlaces)
        XCTAssertEqual(BookJourneyCardRenderer.render(before.card, wording: english)?.png,
                       BookJourneyCardRenderer.render(after.card, wording: english)?.png)
    }

    func testNamedChineseChaptersUseStartAndEndWithNoAuthorOrPrivateNames() throws {
        let (journal, library) = try sources()
        let named = UITestJourneyFixture.Fixture(title: "河边的灯", author: "", chapters: ["晨雾", "私密的名字", "归途"],
                                                progress: 0.8, readMinutesAgo: 0)
        journal.save(PlaceEdition(fingerprint: edition, title: named.title, author: named.author, format: .epub,
                                  chapters: UITestJourneyFixture.outline(named)))
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        XCTAssertNil(journey.card.author)
        let card = try XCTUnwrap(BookJourneyCardRenderer.render(journey.card, wording: english))
        XCTAssertTrue(card.accessibilityLabel.hasPrefix("河边的灯. 5 days"))
        XCTAssertTrue(card.accessibilityLabel.contains("Start"))
        XCTAssertTrue(card.accessibilityLabel.hasSuffix("End"))
        for privateName in named.chapters + ["Café by the river", "Aiko Maren"] {
            XCTAssertFalse(card.accessibilityLabel.contains(privateName))
        }
        let artifact = XCTAttachment(data: card.png, uniformTypeIdentifier: UTType.png.identifier)
        artifact.name = "Named Chinese chapters, no author.png"
        artifact.lifetime = .keepAlways
        add(artifact)
    }

    func testCityOptionsStartEmptyAndAreDisabledUnlessExplicitlyEnabledInTests() throws {
        let (journal, library) = try sources()
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        let candidates = journey.cityCandidates + [.init(id: "another", name: "Nara")]
        var disabled = BookJourneyCityPicker.Options()
        XCTAssertFalse(disabled.enabled)
        XCTAssertFalse(disabled.toggle(candidates[0].id, among: candidates))
        XCTAssertNil(disabled.names(among: candidates))

        var options = BookJourneyCityPicker.Options(enabled: true)
        XCTAssertNil(options.names(among: candidates))
        let noNames = try XCTUnwrap(BookJourneyCardRenderer.render(journey.card, wording: english))
        XCTAssertTrue(options.toggle(candidates[0].id, among: candidates))
        let one = try XCTUnwrap(BookJourneyCardRenderer.render(journey.card, wording: english, cities: options.names(among: candidates)))
        XCTAssertTrue(options.toggle(candidates[1].id, among: candidates))
        XCTAssertFalse(options.canChoose(candidates[2].id))
        XCTAssertFalse(options.toggle(candidates[2].id, among: candidates))
        let two = try XCTUnwrap(BookJourneyCardRenderer.render(journey.card, wording: english, cities: options.names(among: candidates)))
        XCTAssertNotEqual(one.png, noNames.png)
        XCTAssertNotEqual(two.png, one.png)
        XCTAssertTrue(one.accessibilityLabel.hasSuffix("Kyoto"))
        XCTAssertTrue(two.accessibilityLabel.hasSuffix("Kyoto. Tokyo"))
        XCTAssertNil(BookJourneyCityPicker.Options(enabled: true).names(among: candidates))
    }

    func testProviderRefusesAStaleJournalAndRevocationBeforeReadingBytes() async throws {
        let (journal, library) = try sources()
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        let card = try XCTUnwrap(BookJourneyCardRenderer.render(journey.card, wording: english))
        let privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
        privacy.observe(sceneActive: true, captured: false)
        let activity = BookJourneyShareActivity(png: card.png) {
            privacy.state.isPrivate && journey.isCurrent(journal: journal, library: library)
        }
        let provider = try XCTUnwrap(activity.configuration().itemProvidersForActivityItemsConfiguration.first)
        privacy.observe(sceneActive: true, captured: true)
        privacy.reveal()
        await assertUnavailable(provider)
        privacy.observe(sceneActive: false, captured: false)
        await assertUnavailable(provider)
        privacy.observe(sceneActive: true, captured: false)
        let (_, bytes) = try await file(from: provider)
        XCTAssertEqual(bytes, card.png)

        XCTAssertTrue(journal.setPersonalName("Private label", area: UITestJourneyFixture.kyotoCafe))
        await assertUnavailable(provider)
        let fresh = BookJourneyShareActivity(png: card.png) { true }
        let cancelled = try XCTUnwrap(fresh.configuration().itemProvidersForActivityItemsConfiguration.first)
        fresh.revoke()
        await assertUnavailable(cancelled)
    }

    private func file(from provider: NSItemProvider) async throws -> (String, Data) {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.png.identifier) { url, error in
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    continuation.resume(returning: (url.lastPathComponent, try Data(contentsOf: url)))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func assertUnavailable(_ provider: NSItemProvider, line: UInt = #line) async {
        do {
            _ = try await file(from: provider)
            XCTFail("An obsolete item provider delivered a file", line: line)
        } catch {}
    }
}
