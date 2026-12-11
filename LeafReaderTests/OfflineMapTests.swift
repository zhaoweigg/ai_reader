import CoreLocation
import UIKit
import XCTest
@testable import LeafReader

final class OfflineMapTests: XCTestCase {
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

    func testFitAcrossDateLineAndZoomAtGestureAnchor() {
        let pins = [169.0, -169.0].map { longitude in
            OfflineMapPin(id: String(longitude), coordinate: CLLocationCoordinate2D(latitude: 40, longitude: longitude),
                          radius: 2_000, title: "Fixture")
        }
        let size = CGSize(width: 366, height: 414)
        let camera = OfflineMapCamera.fit(pins, in: size)
        XCTAssertLessThan(min(camera.center.x, 1 - camera.center.x), 0.001)
        XCTAssertGreaterThan(camera.scale, OfflineMapCamera.world(size).scale * 8)

        let projected = OfflineMapCamera.project(pins[0].coordinate)
        let anchor = camera.screen(projected, in: size)
        let zoomed = camera.zoomed(by: 1.75, around: anchor, in: size)
        XCTAssertEqual(zoomed.screen(projected, in: size).x, anchor.x, accuracy: 0.01)
        XCTAssertEqual(zoomed.screen(projected, in: size).y, anchor.y, accuracy: 0.01)
        XCTAssertEqual(zoomed.metresPerPoint, camera.metresPerPoint / 1.75, accuracy: 0.01)
    }

    @MainActor
    func testEdgeCalloutFitsAboveNeighboringKyotoAndTokyoPins() throws {
        let bounds = CGRect(x: 8, y: 8, width: 346, height: 284)
        let kyoto = CGPoint(x: 47, y: 160)
        let pins = [
            CGRect(x: 35, y: 148, width: 24, height: 24),
            CGRect(x: 47, y: 146, width: 24, height: 24),
            CGRect(x: 0, y: 244, width: 362, height: 56),
        ]
        let label = try XCTUnwrap(OfflineMapView.calloutFrame(
            size: CGSize(width: 140, height: 42), near: kyoto, in: bounds, avoiding: pins
        ))
        XCTAssertTrue(bounds.contains(label))
        XCTAssertEqual(label.minX, bounds.minX)
        XCTAssertLessThan(label.maxY, kyoto.y)
        XCTAssertFalse(pins.contains { $0.insetBy(dx: -3, dy: -3).intersects(label) })
    }

    @MainActor
    func testMapHitViewRejectsTheExteriorDragAndRoundedCorners() {
        let page = UIScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 820))
        let map = OfflineMapHitView(frame: CGRect(x: 16, y: 326, width: 370, height: 410))
        // A descendant with generous hit bounds still cannot take a hit outside the map.
        let content = UIView(frame: map.bounds.insetBy(dx: -20, dy: -20))
        map.addSubview(content)
        page.addSubview(map)

        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 318), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 738), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 17, y: 327), with: nil), page)
        XCTAssertIdentical(page.hitTest(CGPoint(x: 201, y: 327), with: nil), content)
    }

    func testCameraFitsRecordedUncertaintyAndPansByScreenPoints() {
        let size = CGSize(width: 366, height: 404)
        let pin = OfflineMapPin(id: "wide", coordinate: kyoto, radius: 20_000, title: "Fixture")
        let camera = OfflineMapCamera.fit([pin], in: size)
        XCTAssertGreaterThan(camera.radius(pin), 100)
        XCTAssertLessThan(camera.radius(pin), size.width / 2)
        let projected = OfflineMapCamera.project(kyoto)
        let moved = camera.moved(CGSize(width: 42, height: -62))
        XCTAssertEqual(moved.screen(projected, in: size).x, size.width / 2 + 42, accuracy: 0.01)
        XCTAssertEqual(moved.screen(projected, in: size).y, size.height / 2 - 62, accuracy: 0.01)
    }
}
