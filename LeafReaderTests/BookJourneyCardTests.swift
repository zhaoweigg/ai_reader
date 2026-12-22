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
        let privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
        privacy.observe(sceneActive: true, captured: false)
        var preview = BookJourneyCardPreview(journey, restores: journal.recoveryHistory.restored, wording: english)
        XCTAssertTrue(preview.choice.chosen.isEmpty)
        XCTAssertEqual(preview.candidates.map(\.name), ["Kyoto", "Tokyo"])

        // Tick Tokyo first. The two-city card must still print in candidate order.
        let expectedNames = [[], ["Tokyo"], ["Kyoto", "Tokyo"]]
        for (count, names) in expectedNames.enumerated() {
            if count > 0 {
                var choice = preview.choice
                XCTAssertTrue(choice.toggle(preview.candidates[2 - count].id, among: preview.candidates))
                preview.apply(choice, wording: english)
            }
            XCTAssertEqual(preview.choice.names(among: preview.candidates), names)
            let card = try XCTUnwrap(preview.card)
            XCTAssertEqual(card.image.size, CGSize(width: 1248, height: 1560))
            XCTAssertTrue(card.accessibilityLabel.contains("5 days with this book"))
            XCTAssertTrue(card.accessibilityLabel.hasSuffix((["Ch. 12"] + names).joined(separator: ". ")))
            for hidden in ["Kyoto", "Tokyo", "Café by the river", "November"] where !names.contains(hidden) {
                XCTAssertFalse(card.accessibilityLabel.contains(hidden))
            }

            let activity = try XCTUnwrap(preview.activity(edition: edition, journal: journal, library: library, privacy: privacy))
            let providers = activity.configuration().itemProvidersForActivityItemsConfiguration
            XCTAssertEqual(providers.count, 1)
            let provider = try XCTUnwrap(providers.first)
            XCTAssertEqual(provider.suggestedName, "Book journey.png")
            XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.png.identifier])
            let (filename, data) = try await file(from: provider)
            XCTAssertEqual(filename, "Book journey.png")
            XCTAssertEqual(data, card.png)
            try assertPNGHasOnlyPixels(data)
            attach(data, named: "Recipient - \(count) cities.png")
        }
    }

    private func assertPNGHasOnlyPixels(_ data: Data) throws {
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
    }

    private func attach(_ data: Data, named filename: String) {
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

    func testPositionWithTheSameTownLeavesTheSharedPNGAndItsPresentationIdentical() async throws {
        let (journal, library) = try sources()
        let before = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        var visit = try XCTUnwrap(journal.visits(for: edition).first { $0.areaID.flatMap(journal.area)?.label?.city == "Kyoto" })
        let area = try XCTUnwrap(visit.areaID.flatMap(journal.area))
        visit.position = PlaceFix(latitude: 35.00521, longitude: 135.77161, accuracy: 8,
                                  timestamp: Date(timeIntervalSinceReferenceDate: 800_100_200))
        journal.record(visit, namer: { _, _ in area.label })
        let after = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        XCTAssertEqual(before.fingerprint, after.fingerprint)
        XCTAssertEqual(before.cityCandidates, after.cityCandidates)
        let privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
        privacy.observe(sceneActive: true, captured: false)
        var previews = [before, after].map { BookJourneyCardPreview($0, restores: journal.recoveryHistory.restored, wording: english) }
        for index in previews.indices {
            let candidate = try XCTUnwrap(previews[index].candidates.first { $0.name == "Kyoto" })
            var choice = previews[index].choice
            XCTAssertTrue(choice.toggle(candidate.id, among: previews[index].candidates))
            previews[index].apply(choice, wording: english)
        }
        let first = try XCTUnwrap(previews[0].card)
        let current = try XCTUnwrap(previews[1].card)
        XCTAssertEqual(first.png, current.png)
        XCTAssertEqual(first.accessibilityLabel, current.accessibilityLabel)
        let activity = try XCTUnwrap(previews[1].activity(edition: edition, journal: journal, library: library, privacy: privacy))
        let provider = try XCTUnwrap(activity.configuration().itemProvidersForActivityItemsConfiguration.first)
        let (filename, data) = try await file(from: provider)
        XCTAssertEqual(filename, "Book journey.png")
        XCTAssertEqual(provider.suggestedName, filename)
        XCTAssertEqual(data, first.png)
        try assertPNGHasOnlyPixels(data)
        for coordinate in ["35.00521", "135.77161"] {
            XCTAssertNil(data.range(of: Data(coordinate.utf8)))
            XCTAssertFalse(current.accessibilityLabel.contains(coordinate))
        }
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

    func testAnotherBooksNewVisitKeepsTheCitiesAndTheActivityAvailable() async throws {
        let (journal, library) = try sources()
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        let privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
        privacy.observe(sceneActive: true, captured: false)
        var preview = BookJourneyCardPreview(journey, restores: journal.recoveryHistory.restored, wording: english)
        var choice = preview.choice
        let kyoto = try XCTUnwrap(preview.candidates.first)
        XCTAssertTrue(choice.toggle(kyoto.id, among: preview.candidates))
        preview.apply(choice, wording: english)
        let activity = try XCTUnwrap(preview.activity(edition: edition, journal: journal, library: library, privacy: privacy))
        let provider = try XCTUnwrap(activity.configuration().itemProvidersForActivityItemsConfiguration.first)

        let other = "other-book"
        XCTAssertTrue(journal.save(PlaceEdition(fingerprint: other, title: "Another Book", author: "", format: .epub,
                                                chapters: UITestPlacesFixture.outline)))
        let revision = journal.recoveryHistory.revision
        XCTAssertNotNil(journal.record(PlaceVisit(edition: other, day: LocalDay(year: 2026, month: 11, day: 10),
                                                mode: .read, range: UITestPlacesFixture.range(0.05, 0.07), areaID: nil)))
        XCTAssertGreaterThan(journal.recoveryHistory.revision, revision)
        let current = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        XCTAssertTrue(preview.source.matches(current, restores: journal.recoveryHistory.restored))
        XCTAssertEqual(preview.choice.names(among: preview.candidates), ["Kyoto"])
        let (_, data) = try await file(from: provider)
        XCTAssertEqual(data, preview.card?.png)
    }

    func testRecheckRejectsSelectedCitiesAfterRestoringTheSameVisibleJournal() async throws {
        let (journal, library) = try sources()
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        let privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
        privacy.observe(sceneActive: true, captured: false)
        var preview = BookJourneyCardPreview(journey, restores: journal.recoveryHistory.restored, wording: english)
        var choice = preview.choice
        let kyoto = try XCTUnwrap(preview.candidates.first)
        XCTAssertTrue(choice.toggle(kyoto.id, among: preview.candidates))
        preview.apply(choice, wording: english)
        let activity = try XCTUnwrap(preview.activity(edition: edition, journal: journal, library: library, privacy: privacy))
        let provider = try XCTUnwrap(activity.configuration().itemProvidersForActivityItemsConfiguration.first)

        let copy = try journal.recoveryCopy(device: UUID(), now: Date())
        try journal.restore(copy, localDevice: UUID())
        let restored = try XCTUnwrap(BookJourney.load(edition: edition, journal: journal, library: library))
        XCTAssertEqual(restored.fingerprint, journey.fingerprint)
        XCTAssertNil(preview.activity(edition: edition, journal: journal, library: library, privacy: privacy))
        await assertUnavailable(provider)
        let refreshed = BookJourneyCardPreview(restored, restores: journal.recoveryHistory.restored, wording: english)
        XCTAssertTrue(refreshed.choice.chosen.isEmpty)
        XCTAssertFalse(try XCTUnwrap(refreshed.card).accessibilityLabel.contains("Kyoto"))
    }

    func testChineseRecipientGetsKyotoAsNamedByOfflineLabels() async throws {
        let (_, library) = try sources()
        let river = ReadingPlaceJournal()
        UITestJourneyFixture.seed(river, fingerprints: [UITestJourneyFixture.river: edition])
        let journey = try XCTUnwrap(BookJourney.load(edition: edition, journal: river, library: library))
        let chinese = BookJourneyCardWording(language: OfflineMapLanguage(locale: Locale(identifier: "zh-Hans")))
        let privacy = ReadingPlacesPrivacySession(observesSystemScene: false)
        privacy.observe(sceneActive: true, captured: false)
        var preview = BookJourneyCardPreview(journey, restores: river.recoveryHistory.restored, wording: chinese)
        XCTAssertEqual(preview.candidates.map(\.name), ["京都"])
        var choice = preview.choice
        XCTAssertTrue(choice.toggle(try XCTUnwrap(preview.candidates.first).id, among: preview.candidates))
        preview.apply(choice, wording: chinese)
        let card = try XCTUnwrap(preview.card)
        XCTAssertTrue(card.accessibilityLabel.hasSuffix("结束。京都"))
        let activity = try XCTUnwrap(preview.activity(edition: edition, journal: river, library: library, privacy: privacy))
        let provider = try XCTUnwrap(activity.configuration().itemProvidersForActivityItemsConfiguration.first)
        let (filename, data) = try await file(from: provider)
        XCTAssertEqual(filename, "Book journey.png")
        XCTAssertEqual(data, card.png)
        try assertPNGHasOnlyPixels(data)
        attach(data, named: "Recipient - 京都.png")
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
