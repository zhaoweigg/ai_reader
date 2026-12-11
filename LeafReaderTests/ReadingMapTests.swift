import CoreLocation
import UIKit
import XCTest
@testable import LeafReader

final class ReadingMapTests: XCTestCase {
    private let kyoto = CLLocationCoordinate2D(latitude: 35.032, longitude: 135.748)

    func testBundledAtlasNamesKyotoInEnglishAndChinese() {
        XCTAssertGreaterThan(OfflineMapAtlas.bundled.countries.count, 200)
        XCTAssertGreaterThan(OfflineMapAtlas.bundled.cities.count, 1_200)
        XCTAssertEqual(OfflinePlaceNamer.label(for: kyoto, uncertainty: 100, locale: Locale(identifier: "en"))?.city, "Kyoto")
        let chinese = OfflinePlaceNamer.label(for: kyoto, uncertainty: 100, locale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(chinese?.city, "京都")
        XCTAssertEqual(chinese?.country, "日本")
        XCTAssertEqual(OfflinePlaceNamer.label(for: kyoto, uncertainty: 100, locale: Locale(identifier: "zh-Hant"))?.city, "京都市")
    }

    func testUncertainOrUnmappedLocationsDoNotInventACity() {
        let english = Locale(identifier: "en")
        XCTAssertEqual(OfflinePlaceNamer.label(for: kyoto, uncertainty: 10_000, locale: english),
                       AreaLabel(country: "Japan"))
        let delhiAndNewDelhi = CLLocationCoordinate2D(latitude: 28.636, longitude: 77.214)
        XCTAssertEqual(OfflinePlaceNamer.label(for: delhiAndNewDelhi, uncertainty: 1_000, locale: english),
                       AreaLabel(country: "India"))
        let ruralJapan = CLLocationCoordinate2D(latitude: 44.019, longitude: 142.108)
        XCTAssertNil(OfflinePlaceNamer.label(for: ruralJapan, uncertainty: 500, locale: english)?.city)
        let lake = CLLocationCoordinate2D(latitude: 47.7, longitude: -88.1)
        XCTAssertNil(OfflinePlaceNamer.label(for: lake, uncertainty: 10_000, locale: english))
        let ocean = CLLocationCoordinate2D(latitude: 10, longitude: -135)
        XCTAssertNil(OfflinePlaceNamer.label(for: ocean, uncertainty: 50))
        XCTAssertNil(OfflinePlaceNamer.label(for: kyoto, uncertainty: -.infinity))
        XCTAssertNil(OfflinePlaceNamer.label(for: kyoto, uncertainty: -1))
    }

    func testFitCrossesTheDateLineTheShortWayAndZoomsAroundTheCentre() {
        let pins = [169.0, -169.0].map { longitude in
            ReadingMapPin(id: String(longitude), coordinate: CLLocationCoordinate2D(latitude: 40, longitude: longitude),
                          radius: 2_000, title: "Fixture")
        }
        let camera = ReadingMapCamera.fit(pins)
        // Centred on the date line, about 22° wide rather than the 338° the long way round.
        XCTAssertEqual(abs(camera.center.longitude), 180, accuracy: 0.5)
        XCTAssertLessThan(camera.longitudeDelta, 40)
        XCTAssertGreaterThan(camera.longitudeDelta, 22)
        XCTAssertFalse(camera.isWorld)

        let zoomed = camera.zoomed(by: 2)
        XCTAssertEqual(zoomed.center.longitude, camera.center.longitude)
        XCTAssertEqual(zoomed.metresPerPoint(width: 366), camera.metresPerPoint(width: 366) / 2, accuracy: 0.01)
        XCTAssertTrue(ReadingMapCamera.world.isWorld)
        XCTAssertEqual(ReadingMapCamera.fit([]), .world)
    }

    @MainActor
    func testMapHitViewRejectsTheExteriorDragAndRoundedCorners() {
        let page = UIScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 820))
        let map = ReadingMapHitView(frame: CGRect(x: 16, y: 326, width: 370, height: 410))
        // A descendant with generous hit bounds still cannot take a hit outside the map.
        let content = UIView(frame: map.bounds.insetBy(dx: -20, dy: -20))
        map.addSubview(content)
        page.addSubview(map)

        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 318), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 738), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 17, y: 327), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 327), with: nil), content)
    }

    func testFitShowsTheRecordedUncertaintyWithTheTownAround() {
        let small = ReadingMapPin(id: "small", coordinate: kyoto, radius: 150, title: "Fixture")
        let camera = ReadingMapCamera.fit([small])
        XCTAssertEqual(camera.center.latitude, kyoto.latitude, accuracy: 0.01)
        XCTAssertEqual(camera.center.longitude, kyoto.longitude, accuracy: 0.01)
        // Even a nearby spot shows about 27 km across, so the map has a town to read.
        XCTAssertEqual(camera.metresPerPoint(width: 366) * 366, ReadingMapCamera.detailWidth, accuracy: 1_500)

        let wide = ReadingMapPin(id: "wide", coordinate: kyoto, radius: 20_000, title: "Fixture")
        let across = ReadingMapCamera.fit([wide]).metresPerPoint(width: 366) * 366
        XCTAssertGreaterThan(across, 40_000)
        XCTAssertLessThan(across, 80_000)
    }

    func testThePrivacySentenceSaysWhatAppleSeesInEachLanguage() {
        let english = ReadingMapPrivacy.text(OfflineMapLanguage(locale: Locale(identifier: "en")))
        XCTAssertTrue(english.contains("Apple sees the area a map shows"))
        XCTAssertTrue(english.contains("never sends Apple your reading places"))
        XCTAssertTrue(ReadingMapPrivacy.text(OfflineMapLanguage(locale: Locale(identifier: "zh-Hans"))).contains("Apple 地图"))
        XCTAssertTrue(ReadingMapPrivacy.text(OfflineMapLanguage(locale: Locale(identifier: "zh-Hant"))).contains("傳送"))
    }
}
